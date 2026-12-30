// Envoi de notifications directement au service d'Apple (APNs).

/** `voice` : cet iPhone veut la voix elle-même comme son de notification. */
export type Device = { token: string; topic: string; sandbox: boolean; voice: boolean };
export type Push = {
  title: string;
  body: string;
  from: string;
  collapseId: string;
  /** Présent pour un message vocal : l'iPhone peut le jouer tout seul. */
  messageId?: string;
  /** Message complet : le module de l'app remplace le son par la voix. */
  voice?: boolean;
};
/** Jeton PushToTalk d'un iPhone, par opposition à une notification classique. */
export const isTalk = (device: Device) => device.topic.endsWith(".voip-ptt");
/** Envoie `push` et renvoie les jetons qui ne sont plus valides. */
export type PushSender = (devices: Device[], push: Push) => Promise<string[]>;

const b64url = (data: Uint8Array | string) => {
  const bytes = typeof data === "string" ? new TextEncoder().encode(data) : data;
  return btoa(String.fromCharCode(...bytes))
    .replaceAll("+", "-").replaceAll("/", "_").replaceAll("=", "");
};

export async function signJwt(keyId: string, teamId: string, p8: string, now = Date.now()) {
  const der = Uint8Array.from(
    atob(p8.replace(/-----[^-]+-----/g, "").replace(/\\n|\s/g, "")),
    (c) => c.charCodeAt(0),
  );
  const algorithm = { name: "ECDSA", namedCurve: "P-256" };
  const key = await crypto.subtle.importKey("pkcs8", der, algorithm, false, ["sign"]);
  const head = b64url(JSON.stringify({ alg: "ES256", kid: keyId }));
  const body = b64url(JSON.stringify({ iss: teamId, iat: Math.floor(now / 1000) }));
  const signature = await crypto.subtle.sign(
    { name: "ECDSA", hash: "SHA-256" },
    key,
    new TextEncoder().encode(`${head}.${body}`),
  );
  return `${head}.${body}.${b64url(new Uint8Array(signature))}`;
}

export function apnsSender(keyId: string, teamId: string, p8: string): PushSender {
  // Apple refuse un jeton de plus d'une heure, et ceux renouvelés trop souvent.
  let cached: { jwt: string; at: number } | undefined;

  return async (devices, push) => {
    if (!cached || Date.now() - cached.at > 40 * 60_000) {
      cached = { jwt: await signJwt(keyId, teamId, p8), at: Date.now() };
    }
    const jwt = cached.jwt;
    const talkPayload = JSON.stringify({
      aps: {},
      from: push.from,
      name: push.title,
      messageId: push.messageId,
    });
    const alertPayload = JSON.stringify({
      aps: {
        alert: { title: push.title, body: push.body },
        sound: "default",
        "thread-id": push.from,
        ...(push.voice ? { "mutable-content": 1 } : {}),
      },
      from: push.from,
      ...(push.voice ? { messageId: push.messageId } : {}),
    });
    const results = await Promise.all(devices.map(async (device) => {
      const host = device.sandbox ? "api.sandbox.push.apple.com" : "api.push.apple.com";
      try {
        const response = await fetch(`https://${host}/3/device/${device.token}`, {
          method: "POST",
          headers: {
            authorization: `bearer ${jwt}`,
            "apns-topic": device.topic,
            "apns-priority": "10",
            ...(isTalk(device) ? { "apns-push-type": "pushtotalk", "apns-expiration": "0" } : {
              "apns-push-type": "alert",
              "apns-expiration": String(Math.floor(Date.now() / 1000) + 3600),
              // Même identifiant sur l'iPhone et la montre : c'est la même alerte.
              "apns-collapse-id": push.collapseId,
            }),
          },
          body: isTalk(device) ? talkPayload : alertPayload,
        });
        const text = await response.text();
        if (response.ok) return null;
        console.error("APNs", response.status, device.topic, text);
        const dead = response.status === 410 || text.includes("BadDeviceToken");
        return dead ? device.token : null;
      } catch (error) {
        console.error("APNs", device.topic, error);
        return null;
      }
    }));
    return results.filter((token) => token !== null);
  };
}
