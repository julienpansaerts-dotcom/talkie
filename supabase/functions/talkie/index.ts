import postgres from "npm:postgres@3.4.7";
import { apnsSender, type PushSender } from "./apns.ts";
import { createApp } from "./app.ts";

const env = (name: string) => Deno.env.get(name) ?? "";
const bundleId = env("TALKIE_BUNDLE_ID");
const sql = postgres(env("SUPABASE_DB_URL"), { max: 3, idle_timeout: 20, prepare: false });

const configured = env("APNS_KEY_ID") && env("APNS_TEAM_ID") && env("APNS_KEY_P8");
const push: PushSender = configured
  ? apnsSender(env("APNS_KEY_ID"), env("APNS_TEAM_ID"), env("APNS_KEY_P8"))
  : () => {
    console.error("Notifications désactivées : secrets APNS_* absents");
    return Promise.resolve([]);
  };

// deno-lint-ignore no-explicit-any
const runtime = (globalThis as any).EdgeRuntime;

Deno.serve(createApp({
  sql,
  push,
  background: runtime ? (work) => runtime.waitUntil(work) : undefined,
  topics: [bundleId, `${bundleId}.watchkitapp`, `${bundleId}.voip-ptt`],
}));
