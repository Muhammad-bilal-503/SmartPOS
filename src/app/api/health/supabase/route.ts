import { NextResponse } from "next/server";
import { checkSupabaseConnection } from "@/lib/supabase/check";

export async function GET() {
  const result = await checkSupabaseConnection();
  return NextResponse.json(result, { status: result.ok ? 200 : 503 });
}
