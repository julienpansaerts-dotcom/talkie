// Prépare le compte Apple Developer : identifiants de l'app iPhone et de la montre,
// avec les notifications activées. Peut être relancé sans risque.
import { createPrivateKey, sign } from "node:crypto";
import { readFileSync } from "node:fs";

const { ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH, BUNDLE_ID } = process.env;
const b64 = (value) => Buffer.from(JSON.stringify(value)).toString("base64url");
const now = Math.floor(Date.now() / 1000);
const unsigned = `${b64({ alg: "ES256", kid: ASC_KEY_ID, typ: "JWT" })}.${
  b64({ iss: ASC_ISSUER_ID, iat: now, exp: now + 900, aud: "appstoreconnect-v1" })}`;
const key = createPrivateKey(readFileSync(ASC_KEY_PATH));
const jwt = `${unsigned}.${
  sign("sha256", Buffer.from(unsigned), { key, dsaEncoding: "ieee-p1363" }).toString("base64url")}`;

async function api(method, path, data) {
  const response = await fetch(`https://api.appstoreconnect.apple.com/v1/${path}`, {
    method,
    headers: { authorization: `Bearer ${jwt}`, "content-type": "application/json" },
    body: data && JSON.stringify({ data }),
  });
  const json = await response.json().catch(() => ({}));
  if (!response.ok) {
    const detail = json.errors?.map((e) => e.detail ?? e.title).join(" / ");
    throw new Error(`${method} ${path} : ${response.status} ${detail ?? ""}`);
  }
  return json;
}

async function ensureBundleId(identifier, name, wanted) {
  // Le filtre d'Apple accepte aussi les identifiants proches : on vérifie l'égalité.
  const { data } = await api("GET", `bundleIds?filter[identifier]=${identifier}&limit=200`);
  let bundle = data.find((item) => item.attributes.identifier === identifier);
  if (!bundle) {
    ({ data: bundle } = await api("POST", "bundleIds", {
      type: "bundleIds", attributes: { identifier, name, platform: "IOS" },
    }));
    console.log(`Identifiant créé : ${identifier}`);
  }
  const { data: capabilities } = await api("GET", `bundleIds/${bundle.id}/bundleIdCapabilities`);
  for (const capabilityType of wanted) {
    if (capabilities.some((c) => c.attributes.capabilityType === capabilityType)) continue;
    try {
      await api("POST", "bundleIdCapabilities", {
        type: "bundleIdCapabilities",
        attributes: { capabilityType },
        relationships: { bundleId: { data: { type: "bundleIds", id: bundle.id } } },
      });
      console.log(`${capabilityType} activé : ${identifier}`);
    } catch (error) {
      if (capabilityType !== "PUSH_TO_TALK") throw error;
      // Pas documenté dans l'API d'Apple : à défaut, la case se coche à la main.
      console.log(`::warning::Coche « Push to Talk » pour ${identifier} sur developer.apple.com › Identifiers `
        + `(docs/PUBLIER.md, étape 4), si ce n'est pas déjà fait. [${error.message}]`);
    }
  }
}

try {
  await ensureBundleId(BUNDLE_ID, "Talkie", ["PUSH_NOTIFICATIONS", "PUSH_TO_TALK", "APP_GROUPS"]);
  // Le groupe lui-même se rattache à la main, l'API ne le permet pas (docs/PUBLIER.md, étape 4).
  await ensureBundleId(`${BUNDLE_ID}.voix`, "Talkie Voix", ["APP_GROUPS"]);
  await ensureBundleId(`${BUNDLE_ID}.watchkitapp`, "Talkie Watch", ["PUSH_NOTIFICATIONS"]);
  const { data: apps } = await api("GET", `apps?filter[bundleId]=${BUNDLE_ID}`);
  if (!apps.some((app) => app.attributes.bundleId === BUNDLE_ID)) {
    console.log(`::error::Les identifiants sont prêts. Crée maintenant la fiche de l'app dans App Store Connect `
      + `(Apps › + › Nouvelle app, identifiant ${BUNDLE_ID}), puis relance ce workflow. Voir docs/PUBLIER.md, étape 4.`);
    process.exit(1);
  }
  console.log("Compte Apple prêt.");
} catch (error) {
  console.log(`::error::${error.message}`);
  process.exit(1);
}
