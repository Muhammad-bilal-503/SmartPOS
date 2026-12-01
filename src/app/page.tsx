import { Suspense } from "react";
import { checkSupabaseConnection } from "@/lib/supabase/check";

async function ConnectionStatus() {
  const result = await checkSupabaseConnection();

  return (
    <div
      className={`rounded-lg border p-4 ${
        result.ok
          ? "border-green-500 bg-green-50 text-green-900"
          : "border-red-500 bg-red-50 text-red-900"
      }`}
    >
      <p className="font-semibold">
        {result.ok ? "Supabase connection OK" : "Supabase connection failed"}
      </p>
      <ul className="mt-3 space-y-1 text-sm">
        {result.checks.map((c) => (
          <li key={c.name}>
            {c.ok ? "✅" : "❌"} <span className="font-medium">{c.name}:</span> {c.detail}
          </li>
        ))}
      </ul>
      {result.latencyMs !== undefined && (
        <p className="mt-3 text-xs opacity-70">{result.latencyMs} ms</p>
      )}
    </div>
  );
}

export default function Home() {
  return (
    <main className="mx-auto flex min-h-screen max-w-xl flex-col justify-center gap-6 p-8">
      <h1 className="text-3xl font-bold">SmartPOS</h1>
      <Suspense
        fallback={<p className="text-sm text-gray-500">Checking Supabase connection…</p>}
      >
        <ConnectionStatus />
      </Suspense>
    </main>
  );
}
