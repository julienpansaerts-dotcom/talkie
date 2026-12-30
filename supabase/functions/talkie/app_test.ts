// Lancement : scripts/test-server.sh (il faut un Postgres dans DATABASE_URL).
import postgres from "npm:postgres@3.4.7";
import { assert, assertEquals } from "jsr:@std/assert@1";
import { type Device, type Push, signJwt } from "./apns.ts";
import { createApp } from "./app.ts";

const sql = postgres(Deno.env.get("DATABASE_URL")!, { max: 3, onnotice: () => {} });
const pushes: { devices: Device[]; push: Push }[] = [];
let dead: string[] = [];
const app = createApp({
  sql,
  topics: ["app.test", "app.test.watchkitapp", "app.test.voip-ptt"],
  delays: { listening: 400, talk: 400 },
  push: (devices, push) => {
    pushes.push({ devices, push });
    return Promise.resolve(dead);
  },
});

// deno-lint-ignore no-explicit-any
type Json = any;
async function call(method: string, path: string, token?: string, body?: unknown) {
  const response = await app(
    new Request(`http://x/talkie${path}`, {
      method,
      headers: token ? { "x-talkie-token": token } : {},
      body: body === undefined ? undefined : JSON.stringify(body),
    }),
  );
  return { status: response.status, json: await response.json() as Json };
}
const publicKey = btoa("k".repeat(32));
const signUp = async (name: string) =>
  (await call("POST", "/register", undefined, { name, emoji: "🦊", publicKey })).json;
async function friends() {
  const a = await signUp("Alice"), b = await signUp("Bob");
  await call("POST", "/friends", a.token, { code: b.code });
  await call("POST", `/friends/${a.id}`, b.token, {});
  return { a, b };
}
const message = (to: string, extra = {}) => ({
  id: crypto.randomUUID(), to, index: 0, last: true, audio: "QUJD", ...extra,
});
const pause = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));
const options = { sanitizeOps: false, sanitizeResources: false };
const test = (name: string, fn: () => Promise<void>) => Deno.test({ name, fn, ...options });

test("invitation puis acceptation", async () => {
  const a = await signUp("Alice"), b = await signUp("Bob");
  await call("POST", "/devices", b.token, { token: "AB12", topic: "app.test.watchkitapp" });
  pushes.length = 0;
  const code = `${b.code.slice(0, 4)}-${b.code.slice(4)}`.toLowerCase();
  let r = await call("POST", "/friends", a.token, { code });
  assertEquals(r.json.friends[0].status, "invited");
  assertEquals(r.json.friends[0].available, false);
  assertEquals(pushes[0].push.body, "veut te parler sur Talkie");
  assertEquals(pushes[0].devices[0].topic, "app.test.watchkitapp");
  r = await call("GET", "/state", b.token);
  assertEquals(r.json.friends[0].status, "incoming");
  assertEquals((await call("POST", "/messages", a.token, message(b.id))).json.error, "not_friends");
  r = await call("POST", `/friends/${a.id}`, b.token, {});
  assertEquals(r.json.friends[0].status, "friend");
  assertEquals(r.json.friends[0].available, true);
});

test("message : envoyé, notifié, reçu une fois, effacé", async () => {
  const { a, b } = await friends();
  await call("POST", "/devices", b.token, { token: "cd34", topic: "app.test" });
  pushes.length = 0;
  const m = message(b.id);
  assertEquals((await call("POST", "/messages", a.token, m)).status, 200);
  assertEquals((await call("POST", "/messages", a.token, m)).status, 200); // renvoi
  assertEquals(pushes.length, 1);
  assertEquals(pushes[0].push.collapseId, m.id);
  const got = (await call("GET", "/messages", b.token)).json.messages;
  assertEquals(got.length, 1);
  assertEquals([got[0].id, got[0].from, got[0].played], [m.id, a.id, false]);
  assert(typeof got[0].seq === "number" && got[0].age >= 0 && got[0].age < 5);
  assertEquals((await call("GET", `/messages?after=${got[0].seq}`, b.token)).json.messages, []);
  assertEquals((await call("GET", `/messages/${m.id}?after=-1`, b.token)).json.chunks, [
    { index: 0, audio: "QUJD", last: true },
  ]);
  assertEquals((await call("GET", `/messages/${m.id}?after=-1`, a.token)).json.error, "gone");
  await call("DELETE", `/messages/${m.id}`, a.token); // seul le destinataire peut effacer
  assertEquals((await call("GET", "/messages", b.token)).json.messages.length, 1);
  await call("DELETE", `/messages/${m.id}`, b.token);
  assertEquals((await call("GET", "/messages", b.token)).json.messages, []);
  assertEquals((await sql`select 1 from talkie_chunks where message_id = ${m.id}`).length, 0);
  const late = message(b.id, { id: m.id, index: 1 });
  assertEquals((await call("POST", "/messages", a.token, late)).json.error, "gone");
});

test("direct : on reçoit le début avant la fin de la phrase", async () => {
  const { a, b } = await friends();
  const waiting = call("GET", "/messages?wait=10", b.token);
  await pause(300);
  const m = message(b.id, { last: false });
  const start = Date.now();
  await Promise.all([call("POST", "/messages", a.token, m), waiting]);
  assertEquals((await waiting).json.messages[0].id, m.id);
  assertEquals((await call("GET", `/messages/${m.id}?after=-1&wait=5`, b.token)).json.chunks.length, 1);
  const next = call("GET", `/messages/${m.id}?after=0&wait=5`, b.token);
  await pause(200);
  await call("POST", "/messages", a.token, { ...m, index: 1, audio: "REVG", last: true });
  assertEquals((await next).json.chunks, [{ index: 1, audio: "REVG", last: true }]);
  assert(Date.now() - start < 2000);
});

test("app ouverte : pas de notification, sauf si elle ne réagit pas", async () => {
  const { a, b } = await friends();
  await call("POST", "/devices", b.token, { token: "cd35", topic: "app.test" });
  await call("GET", "/messages?wait=0", b.token);
  pushes.length = 0;
  const first = message(b.id);
  const sending = call("POST", "/messages", a.token, first);
  await pause(150);
  await call("GET", `/messages/${first.id}?after=-1`, b.token);
  await sending;
  assertEquals(pushes.length, 0);
  await call("POST", "/messages", a.token, message(b.id));
  assertEquals(pushes.length, 1);
});

test("PushToTalk : l'iPhone parle, avec un second essai et une alerte en secours", async () => {
  const { a, b } = await friends();
  for (const [token, topic] of [["d1", "app.test"], ["d2", "app.test.watchkitapp"],
    ["d3", "app.test.voip-ptt"], ["d4", "app.test.voip-ptt"]]) {
    await call("POST", "/devices", b.token, { token, topic });
  }
  const sent = () => pushes.map((p) => p.devices.map((d) => d.token).sort());
  pushes.length = 0;
  const first = message(b.id);
  const sending = call("POST", "/messages", a.token, first);
  await pause(150);
  await call("GET", `/messages/${first.id}?after=-1`, b.token);
  await sending;
  assertEquals(sent(), [["d2", "d4"]]);
  assertEquals(pushes[0].push.messageId, first.id);
  await call("PATCH", `/messages/${first.id}`, b.token, {});
  assertEquals((await call("GET", "/messages", b.token)).json.messages[0].played, true);
  pushes.length = 0;
  await call("POST", "/messages", a.token, message(b.id));
  assertEquals(sent(), [["d2", "d4"], ["d1", "d4"]]);
  await call("DELETE", "/devices/talk", b.token);
  pushes.length = 0;
  await call("POST", "/messages", a.token, message(b.id));
  assertEquals(sent(), [["d1", "d2"]]);
});

test("voix dans la notification : l'iPhone est prévenu une fois le message complet", async () => {
  const { a, b } = await friends();
  await call("POST", "/devices", b.token, { token: "e1", topic: "app.test", voice: true });
  await call("POST", "/devices", b.token, { token: "e2", topic: "app.test.watchkitapp" });
  const sent = () => pushes.map((p) => [p.devices.map((d) => d.token).join(), p.push.voice === true]);
  pushes.length = 0;
  const m = message(b.id, { last: false });
  await call("POST", "/messages", a.token, m);
  assertEquals(sent(), [["e2", false]]);
  const end = { ...m, index: 1, last: true };
  await call("POST", "/messages", a.token, end);
  await call("POST", "/messages", a.token, end); // renvoi
  assertEquals(sent(), [["e2", false], ["e1", true]]);
  assertEquals(pushes[1].push.messageId, m.id);
  // Déjà écouté ailleurs : la voix ne ressort pas.
  pushes.length = 0;
  const heard = message(b.id, { last: false });
  await call("POST", "/messages", a.token, heard);
  await call("GET", `/messages/${heard.id}?after=-1`, b.token);
  await call("POST", "/messages", a.token, { ...heard, index: 1, last: true });
  assertEquals(sent(), [["e2", false]]);
  // Retour à la notification simple.
  await call("POST", "/devices", b.token, { token: "e1", topic: "app.test" });
  pushes.length = 0;
  await call("POST", "/messages", a.token, message(b.id));
  assertEquals(pushes.map((p) => p.devices.length), [2]);
  assertEquals(pushes[0].push.voice, undefined);
});

test("indisponible : pas de message ni de notification", async () => {
  const { a, b } = await friends();
  await call("POST", "/devices", b.token, { token: "ef56", topic: "app.test" });
  await call("PATCH", "/me", b.token, { available: false });
  pushes.length = 0;
  assertEquals((await call("GET", "/state", a.token)).json.friends[0].available, false);
  assertEquals((await call("POST", "/messages", a.token, message(b.id))).json.error, "unavailable");
  assertEquals(pushes.length, 0);
});

test("retirer un ami coupe dans les deux sens", async () => {
  const { a, b } = await friends();
  await call("POST", "/messages", a.token, message(b.id));
  await call("DELETE", `/friends/${a.id}`, b.token);
  assertEquals((await call("GET", "/state", a.token)).json.friends, []);
  assertEquals((await call("GET", "/messages", b.token)).json.messages, []);
  assertEquals((await call("POST", "/messages", a.token, message(b.id))).status, 403);
});

test("un message jamais écouté disparaît après 24 h", async () => {
  const { a, b } = await friends();
  const m = message(b.id);
  await call("POST", "/messages", a.token, m);
  await sql`update talkie_messages set created_at = now() - interval '25 hours' where id = ${m.id}`;
  assertEquals((await call("GET", "/messages", b.token)).json.messages, []);
  assertEquals((await call("GET", "/health")).json, { ok: true });
  assertEquals((await sql`select 1 from talkie_messages where id = ${m.id}`).length, 0);
});

test("suppression du compte et des jetons morts", async () => {
  const { a, b } = await friends();
  await call("POST", "/devices", b.token, { token: "aa99", topic: "app.test" });
  dead = ["aa99"];
  await call("POST", "/messages", a.token, message(b.id));
  dead = [];
  assertEquals((await sql`select 1 from talkie_devices where token = 'aa99'`).length, 0);
  await call("DELETE", "/me", b.token);
  assertEquals((await call("GET", "/state", b.token)).status, 401);
  assertEquals((await call("GET", "/state", a.token)).json.friends, []);
});

test("entrées refusées", async () => {
  const { a, b } = await friends();
  const errors: [Promise<{ json: Json }>, string][] = [
    [call("GET", "/state", "faux"), "unauthorized"],
    [call("GET", "/state"), "unauthorized"],
    [call("POST", "/register", undefined, { name: " ", emoji: "x", publicKey }), "invalid_name"],
    [call("POST", "/register", undefined, { name: "x", emoji: "x", publicKey: "a" }), "invalid_public_key"],
    [call("POST", "/friends", a.token, { code: a.code }), "own_code"],
    [call("POST", "/friends", a.token, { code: "ZZZZZZZZ" }), "unknown_code"],
    [call("POST", `/friends/${crypto.randomUUID()}`, a.token, {}), "no_invitation"],
    [call("POST", "/devices", a.token, { token: "ab", topic: "autre.app" }), "invalid_topic"],
    [call("POST", "/messages", a.token, message(b.id, { index: -1 })), "invalid_index"],
    [call("POST", "/messages", a.token, message(b.id, { audio: "A".repeat(80_001) })), "audio_too_long"],
    [call("DELETE", "/messages/1", a.token), "invalid_id"],
    [call("POST", "/devices", a.token, { token: "a".repeat(2001), topic: "app.test" }), "invalid_token"],
    [call("GET", "/rien", a.token), "not_found"],
  ];
  for (const [response, code] of errors) assertEquals((await response).json.error, code);
});

test("le jeton APNs est un JWT ES256 valide", async () => {
  const algorithm = { name: "ECDSA", namedCurve: "P-256" };
  const pair = await crypto.subtle.generateKey(algorithm, true, ["sign", "verify"]) as CryptoKeyPair;
  const der = new Uint8Array(await crypto.subtle.exportKey("pkcs8", pair.privateKey));
  const p8 = `-----BEGIN PRIVATE KEY-----\n${btoa(String.fromCharCode(...der))}\n-----END PRIVATE KEY-----`;
  const [head, body, signature] = (await signJwt("KEY", "TEAM", p8, 5000)).split(".");
  const decode = (s: string) =>
    Uint8Array.from(atob(s.replaceAll("-", "+").replaceAll("_", "/")), (c) => c.charCodeAt(0));
  assertEquals(JSON.parse(new TextDecoder().decode(decode(body))), { iss: "TEAM", iat: 5 });
  assert(await crypto.subtle.verify(
    { name: "ECDSA", hash: "SHA-256" }, pair.publicKey, decode(signature),
    new TextEncoder().encode(`${head}.${body}`),
  ));
});
