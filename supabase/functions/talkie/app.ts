import type { Sql } from "npm:postgres@3.4.7";
import { type Device, isTalk, type Push, type PushSender } from "./apns.ts";

type User = { id: string; name: string; emoji: string; code: string; available: boolean };
type Options = {
  sql: Sql;
  push: PushSender;
  /** Travail à finir après la réponse (envoi des notifications). */
  background?: (work: Promise<unknown>) => void;
  /** Destinataires de notifications acceptés ; le premier est l'app iPhone. */
  topics: string[];
  /** Attentes avant de vérifier si un message est bien reçu (raccourcies dans les tests). */
  delays?: { listening: number; talk: number };
};

class HttpError extends Error {
  constructor(public status: number, public code: string) {
    super(code);
  }
}
const fail = (status: number, code: string): never => {
  throw new HttpError(status, code);
};

const MAX_AUDIO = 80_000; // caractères base64, soit environ 7 s de voix par morceau
const MAX_CHUNKS = 400;
const MAX_PENDING = 50;
const MAX_FRIENDS = 50;
const MAX_SIGNUPS_PER_DAY = 100;
const ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"; // sans I, L, O, 0, 1
const UUID = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;

const hex = (bytes: Uint8Array) =>
  Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
const sha256 = async (text: string) =>
  hex(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text))));
const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

function newCode() {
  let code = "";
  while (code.length < 8) {
    const byte = crypto.getRandomValues(new Uint8Array(1))[0];
    // Rejette le reste pour que chaque caractère soit équiprobable.
    if (byte < 256 - (256 % ALPHABET.length)) code += ALPHABET[byte % ALPHABET.length];
  }
  return code;
}

function text(value: unknown, field: string, max: number): string {
  if (typeof value !== "string") return fail(400, `invalid_${field}`);
  const clean = value.trim();
  if (!clean || [...clean].length > max) return fail(400, `invalid_${field}`);
  return clean;
}
function uuid(value: unknown): string {
  return typeof value === "string" && UUID.test(value) ? value : fail(400, "invalid_id");
}

export function createApp({ sql, push, background, topics, delays = { listening: 2500, talk: 6000 } }: Options) {
  async function deliver(devices: Device[], message: Push) {
    if (!devices.length) return;
    const dead = await push(devices, message);
    if (dead.length) await sql`delete from talkie_devices where token in ${sql(dead)}`;
  }

  async function notify(userId: string, message: Push) {
    const devices = await sql<Device[]>`
      select d.token, d.topic, d.sandbox, d.voice from talkie_devices d
      join talkie_users u on u.id = d.user_id
      where d.user_id = ${userId} and u.available`;
    // PushToTalk est réservé à la voix.
    await deliver(devices.filter((d) => !isTalk(d)), message);
  }
  async function later(work: Promise<unknown>) {
    const safe = work.catch((error) => console.error("notification", error));
    if (background) background(safe);
    else await safe;
  }

  async function authenticate(request: Request): Promise<User> {
    const token = request.headers.get("x-talkie-token") ?? fail(401, "unauthorized");
    const [user] = await sql<User[]>`
      select id, name, emoji, code, available from talkie_users
      where token_hash = ${await sha256(token)}`;
    return user ?? fail(401, "unauthorized");
  }

  async function register(body: Record<string, unknown>) {
    const name = text(body.name, "name", 30);
    const emoji = text(body.emoji, "emoji", 16);
    const publicKey = text(body.publicKey, "public_key", 44);
    if (!/^[A-Za-z0-9+/]{43}=$/.test(publicKey)) fail(400, "invalid_public_key");
    const [{ count }] = await sql`
      select count(*)::int as count from talkie_users where created_at > now() - interval '1 day'`;
    if (count >= MAX_SIGNUPS_PER_DAY) fail(429, "too_many_signups");
    const token = hex(crypto.getRandomValues(new Uint8Array(32)));
    const [user] = await sql`
      insert into talkie_users (name, emoji, code, public_key, token_hash)
      values (${name}, ${emoji}, ${newCode()}, ${publicKey}, ${await sha256(token)})
      returning id, code`;
    return { id: user.id, code: user.code, token };
  }

  async function state(me: User) {
    // `mine` : j'ai invité ou accepté ; `theirs` : l'autre l'a fait.
    const friends = await sql`
      select u.id, u.name, u.emoji, u.public_key as "publicKey",
        case when mine.from_id is null then 'incoming'
             when theirs.from_id is null then 'invited'
             else 'friend' end as status,
        (u.available and mine.from_id is not null and theirs.from_id is not null) as available
      from talkie_users u
      left join talkie_links mine on mine.from_id = ${me.id} and mine.to_id = u.id
      left join talkie_links theirs on theirs.to_id = ${me.id} and theirs.from_id = u.id
      where mine.from_id is not null or theirs.from_id is not null
      order by lower(u.name), u.id`;
    return { me, friends };
  }

  const purge = () =>
    sql`delete from talkie_messages where created_at < now() - interval '24 hours'`;

  const isLinked = async (from: string, to: string) =>
    (await sql`select 1 from talkie_links where from_id = ${from} and to_id = ${to}`).length > 0;

  async function link(me: User, otherId: string) {
    const [{ count }] = await sql`
      select count(*)::int as count from talkie_links where from_id = ${me.id}`;
    if (count >= MAX_FRIENDS) fail(409, "too_many_friends");
    const inserted = await sql`
      insert into talkie_links (from_id, to_id) values (${me.id}, ${otherId})
      on conflict do nothing returning 1`;
    if (!inserted.length) return;
    const accepted = await isLinked(otherId, me.id);
    await later(notify(otherId, {
      title: `${me.emoji} ${me.name}`,
      body: accepted ? "a accepté ton invitation Talkie" : "veut te parler sur Talkie",
      from: me.id,
      collapseId: `link-${me.id}`,
    }));
  }

  /** Un morceau de voix. Le premier crée le message et prévient l'autre. */
  async function sendChunk(me: User, body: Record<string, unknown>) {
    const id = uuid(body.id);
    const { index, audio, last } = body;
    if (typeof index !== "number" || !Number.isInteger(index) || index < 0 || index > MAX_CHUNKS) {
      return fail(400, "invalid_index");
    }
    if (typeof audio !== "string" || !audio) return fail(400, "invalid_audio");
    if (audio.length > MAX_AUDIO) fail(413, "audio_too_long");
    if (typeof last !== "boolean") return fail(400, "invalid_last");

    let created = false;
    const to = index === 0 ? uuid(body.to) : "";
    if (index === 0) {
      if (!(await isLinked(me.id, to)) || !(await isLinked(to, me.id))) fail(403, "not_friends");
      const [target] = await sql`select available from talkie_users where id = ${to}`;
      if (!target?.available) fail(409, "unavailable");
      await purge();
      const [{ count }] = await sql`
        select count(*)::int as count from talkie_messages
        where from_id = ${me.id} and to_id = ${to}`;
      if (count >= MAX_PENDING) fail(429, "too_many_pending");
      created = (await sql`
        insert into talkie_messages (id, from_id, to_id) values (${id}, ${me.id}, ${to})
        on conflict (id) do nothing returning 1`).length > 0;
    }
    // Un renvoi après coupure réseau garde le même index : pas de doublon.
    const added = await sql`
      insert into talkie_chunks (message_id, index, audio, last)
      select id, ${index}, ${audio}, ${last} from talkie_messages
      where id = ${id} and from_id = ${me.id}
      on conflict do nothing returning 1`;
    const [message] = await sql`
      select to_id as to from talkie_messages where id = ${id} and from_id = ${me.id}`;
    if (!message) fail(404, "gone"); // déjà écouté et effacé, ou ami retiré
    if (created) await later(announce(me, to, id));
    if (last && added.length) await later(announceVoice(me, message.to, id));
  }

  const voicePush = (me: User, id: string) => ({
    title: `${me.emoji} ${me.name}`,
    body: "🎙️ te parle — touche pour écouter",
    from: me.id,
    collapseId: id,
    messageId: id,
  });
  const waitsToBeHeard = async (id: string) =>
    (await sql`select 1 from talkie_messages where id = ${id} and not received`).length > 0;

  /** Vrai si une app ouverte joue déjà la voix : inutile de prévenir. */
  async function heardLive(to: string, id: string) {
    const [user] = await sql`
      select listening_until > now() as listening from talkie_users where id = ${to}`;
    // Sauf si l'app vient d'être fermée : on vérifie.
    if (user?.listening) await sleep(delays.listening);
    return !(await waitsToBeHeard(id));
  }

  async function devicesOf(to: string) {
    const devices = await sql<Device[]>`
      select token, topic, sandbox, voice from talkie_devices where user_id = ${to}`;
    return {
      talk: devices.filter(isTalk),
      phone: devices.filter((d) => d.topic === topics[0]),
      watch: devices.filter((d) => !isTalk(d) && d.topic !== topics[0]),
    };
  }

  /** La personne commence à parler. */
  async function announce(me: User, to: string, id: string) {
    const push = voicePush(me, id);
    if (await heardLive(to, id)) return;
    const { talk, phone, watch } = await devicesOf(to);
    // Ceux qui veulent la voix dans la notification sont prévenus à la fin : `announceVoice`.
    if (!talk.length) return await deliver([...watch, ...phone.filter((d) => !d.voice)], push);
    // L'iPhone parle tout seul. S'il n'a pas réagi : second essai, et alerte classique.
    await deliver([...talk, ...watch], push);
    await sleep(delays.talk);
    if (await waitsToBeHeard(id)) await deliver([...talk, ...phone], push);
  }

  /** La personne a fini de parler : la voix entière peut servir de son de notification. */
  async function announceVoice(me: User, to: string, id: string) {
    const { talk, phone } = await devicesOf(to);
    const voice = phone.filter((d) => d.voice);
    if (talk.length || !voice.length || await heardLive(to, id)) return;
    await deliver(voice, { ...voicePush(me, id), voice: true });
  }

  /** Attente longue : la réponse part dès que `read` trouve quelque chose. */
  async function poll<T>(url: URL, signal: AbortSignal, every: number, read: () => Promise<T[]>) {
    const wait = Math.min(Math.max(Number(url.searchParams.get("wait")) || 0, 0), 25);
    const deadline = Date.now() + wait * 1000;
    while (true) {
      const rows = await read();
      if (rows.length || signal.aborted || Date.now() >= deadline) return rows;
      await sleep(every);
    }
  }
  function position(url: URL) {
    const after = Number(url.searchParams.get("after") ?? 0);
    return Number.isSafeInteger(after) && after >= -1 ? after : fail(400, "invalid_after");
  }

  /** Les messages qui m'attendent, y compris ceux en train d'être dits. */
  async function inbox(me: User, url: URL, signal: AbortSignal) {
    const after = position(url);
    if (url.searchParams.has("wait")) {
      await sql`
        update talkie_users set listening_until = now() + interval '25 seconds'
        where id = ${me.id}`;
    }
    const messages = await poll(url, signal, 250, () => sql`
      select m.seq::float8 as seq, m.id, m.from_id as "from", m.played,
        extract(epoch from now() - m.created_at)::float8 as age
      from talkie_messages m
      where m.to_id = ${me.id} and m.seq > ${after}
        and m.created_at > now() - interval '24 hours'
      order by m.seq limit 20`);
    return { messages };
  }

  /** La voix d'un message, à partir du morceau qui suit `after`. */
  async function listen(me: User, id: string, url: URL, signal: AbortSignal) {
    const after = position(url);
    const found = await sql`
      update talkie_messages set received = true where id = ${id} and to_id = ${me.id} returning 1`;
    if (!found.length) fail(404, "gone");
    const chunks = await poll(url, signal, 120, () => sql`
      select index, audio, last from talkie_chunks
      where message_id = ${id} and index > ${after} order by index limit 20`);
    return { chunks };
  }

  async function route(request: Request): Promise<unknown> {
    const url = new URL(request.url);
    // Supabase transmet le chemin avec le nom de la fonction en préfixe.
    const path = url.pathname.replace(/^\/functions\/v1/, "").replace(/^\/talkie/, "") || "/";
    const key = `${request.method} ${path}`;
    if (key === "GET /health") {
      await purge(); // appelé chaque jour par le workflow « Réveil du serveur »
      return { ok: true };
    }

    let body: Record<string, unknown> = {};
    if (["POST", "PATCH"].includes(request.method)) {
      if (Number(request.headers.get("content-length") ?? 0) > MAX_AUDIO + 2000) {
        fail(413, "audio_too_long");
      }
      const parsed = await request.json().catch(() => null);
      if (typeof parsed !== "object" || !parsed || Array.isArray(parsed)) fail(400, "invalid_json");
      body = parsed;
    }
    if (key === "POST /register") return await register(body);

    const me = await authenticate(request);
    switch (key) {
      case "GET /state":
        return await state(me);
      case "PATCH /me": {
        const name = body.name === undefined ? me.name : text(body.name, "name", 30);
        const emoji = body.emoji === undefined ? me.emoji : text(body.emoji, "emoji", 16);
        const available = body.available ?? me.available;
        if (typeof available !== "boolean") return fail(400, "invalid_available");
        await sql`
          update talkie_users set name = ${name}, emoji = ${emoji}, available = ${available}
          where id = ${me.id}`;
        return { ok: true };
      }
      case "DELETE /me":
        await sql`delete from talkie_users where id = ${me.id}`;
        return { ok: true };
      case "POST /devices": {
        const token = text(body.token, "token", 2000).toLowerCase(); // longueur variable, dit Apple
        const topic = text(body.topic, "topic", 200);
        if (!/^[0-9a-f]+$/.test(token)) fail(400, "invalid_token");
        if (!topics.includes(topic)) fail(400, "invalid_topic");
        if (topic.endsWith(".voip-ptt")) { // Apple en donne un nouveau à chaque activation
          await sql`delete from talkie_devices where user_id = ${me.id} and topic = ${topic}`;
        }
        await sql`
          insert into talkie_devices (token, user_id, topic, sandbox, voice)
          values (${token}, ${me.id}, ${topic}, ${body.sandbox === true}, ${body.voice === true})
          on conflict (token) do update set user_id = excluded.user_id,
            topic = excluded.topic, sandbox = excluded.sandbox, voice = excluded.voice, updated_at = now()`;
        return { ok: true };
      }
      case "DELETE /devices/talk":
        await sql`
          delete from talkie_devices where user_id = ${me.id} and topic like '%.voip-ptt'`;
        return { ok: true };
      case "POST /friends": {
        const code = text(body.code, "code", 20).toUpperCase().replace(/[^A-Z0-9]/g, "");
        const [other] = await sql`select id from talkie_users where code = ${code}`;
        if (!other) return fail(404, "unknown_code");
        if (other.id === me.id) fail(400, "own_code");
        await link(me, other.id);
        return await state(me);
      }
      case "POST /messages":
        await sendChunk(me, body);
        return { ok: true };
      case "GET /messages":
        return await inbox(me, url, request.signal);
    }

    let match = path.match(/^\/friends\/([^/]+)$/);
    if (match) {
      const other = uuid(match[1]);
      if (request.method === "POST") { // accepter une invitation reçue
        if (!(await isLinked(other, me.id))) fail(404, "no_invitation");
        await link(me, other);
        return await state(me);
      }
      if (request.method === "DELETE") { // retirer, refuser ou annuler
        await sql`
          delete from talkie_links where (from_id = ${me.id} and to_id = ${other})
            or (from_id = ${other} and to_id = ${me.id})`;
        await sql`
          delete from talkie_messages where (from_id = ${me.id} and to_id = ${other})
            or (from_id = ${other} and to_id = ${me.id})`;
        return await state(me);
      }
    }
    match = path.match(/^\/messages\/([^/]+)$/);
    if (match && request.method === "GET") {
      return await listen(me, uuid(match[1]), url, request.signal);
    }
    if (match && request.method === "PATCH") { // joué tout seul, écran verrouillé
      await sql`
        update talkie_messages set played = true
        where id = ${uuid(match[1])} and to_id = ${me.id}`;
      return { ok: true };
    }
    if (match && request.method === "DELETE") { // écouté : on efface
      await sql`delete from talkie_messages where id = ${uuid(match[1])} and to_id = ${me.id}`;
      return { ok: true };
    }
    return fail(404, "not_found");
  }

  return async (request: Request): Promise<Response> => {
    try {
      return Response.json(await route(request));
    } catch (error) {
      if (error instanceof HttpError) {
        return Response.json({ error: error.code }, { status: error.status });
      }
      console.error(error);
      return Response.json({ error: "server_error" }, { status: 500 });
    }
  };
}
