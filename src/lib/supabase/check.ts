import { connection } from "next/server";
import { createClient } from "./server";
import { getSupabaseEnv } from "./env";

export type ConnectionResult = {
  ok: boolean;
  checkedAt: string;
  latencyMs?: number;
  checks: { name: string; ok: boolean; detail: string }[];
};

// Safe, read-only connectivity check. Touches no tables and exposes no secrets.
export async function checkSupabaseConnection(): Promise<ConnectionResult> {
  await connection(); // opt out of prerendering: this must run per request
  const checks: ConnectionResult["checks"] = [];
  const started = Date.now();

  let env: ReturnType<typeof getSupabaseEnv>;
  try {
    env = getSupabaseEnv();
    checks.push({ name: "Environment variables", ok: true, detail: "Both variables are set." });
  } catch (e) {
    checks.push({
      name: "Environment variables",
      ok: false,
      detail: e instanceof Error ? e.message : "Missing configuration.",
    });
    return { ok: false, checkedAt: new Date().toISOString(), checks };
  }

  // 1) Auth service health endpoint (public, needs only the publishable key).
  try {
    const res = await fetch(`${env.url}/auth/v1/health`, {
      headers: { apikey: env.publishableKey },
      cache: "no-store",
      signal: AbortSignal.timeout(8000),
    });
    checks.push({
      name: "Supabase Auth service reachable",
      ok: res.ok,
      detail: `HTTP ${res.status}`,
    });
  } catch (e) {
    checks.push({
      name: "Supabase Auth service reachable",
      ok: false,
      detail: e instanceof Error ? e.message : "Request failed.",
    });
  }

  // 2) Server client round trip to the REST API. This reads a table that does not
  //    exist, so nothing is created or modified. A "table not found" answer proves the
  //    server was reached and the publishable key was accepted; a 401 / invalid key
  //    answer or a network error counts as a failure.
  try {
    const supabase = await createClient();
    const { error, status } = await supabase
      .from("__connection_check__")
      .select("*")
      .limit(1);
    const reached =
      !error || error.code === "PGRST205" || error.code === "42P01" || status === 404;
    checks.push({
      name: "Server client request (REST)",
      ok: reached,
      detail: reached
        ? "Server answered and accepted the publishable key."
        : `${error?.message ?? "Unexpected response"} (HTTP ${status})`,
    });
  } catch (e) {
    checks.push({
      name: "Server client request (REST)",
      ok: false,
      detail: e instanceof Error ? e.message : "Request failed.",
    });
  }

  return {
    ok: checks.every((c) => c.ok),
    checkedAt: new Date().toISOString(),
    latencyMs: Date.now() - started,
    checks,
  };
}
