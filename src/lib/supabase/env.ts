// Reads Supabase credentials from environment variables only. Nothing is hardcoded.
// NEXT_PUBLIC_* values must be referenced statically so Next.js can inline them in the browser bundle.
const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
const publishableKey = process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY;

export function getSupabaseEnv() {
  const missing: string[] = [];
  if (!url) missing.push("NEXT_PUBLIC_SUPABASE_URL");
  if (!publishableKey) missing.push("NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY");
  if (missing.length > 0 || !url || !publishableKey) {
    throw new Error(
      `Missing Supabase environment variable(s): ${missing.join(", ")}. Add them to .env.local (see .env.example).`,
    );
  }
  return { url, publishableKey };
}
