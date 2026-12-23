import { createClient } from "npm:@supabase/supabase-js@2.116.0"

const url = Deno.env.get("SUPABASE_URL") ?? ""
const anon = Deno.env.get("SUPABASE_ANON_KEY") ?? ""
const enabled = Deno.env.get("AI_ANALYST_ENABLED") === "true"
const allowedOrigins = new Set((Deno.env.get("AI_ALLOWED_ORIGINS") ?? "http://localhost:5173,http://127.0.0.1:5173").split(",").map((value) => value.trim()).filter(Boolean))

Deno.serve(async (request) => {
  const origin = request.headers.get("Origin")
  const cors = origin && allowedOrigins.has(origin) ? {
    "Access-Control-Allow-Origin": origin,
    "Access-Control-Allow-Headers": "authorization, content-type, apikey, x-client-info",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Access-Control-Allow-Credentials": "true",
    "Vary": "Origin",
  } : {}
  if (request.method === "OPTIONS") return new Response(null, { status: origin && !allowedOrigins.has(origin) ? 403 : 204, headers: cors })
  if (request.method !== "POST") return Response.json({ error: "Method not allowed" }, { status: 405, headers: cors })
  const authorization = request.headers.get("Authorization") ?? ""
  const match = authorization.match(/^Bearer\s+([^\s]+)$/i)
  if (!match || !url || !anon) return Response.json({ error: "Authentication is required." }, { status: 401, headers: cors })
  const client = createClient(url, anon, { auth: { persistSession: false, autoRefreshToken: false }, global: { headers: { Authorization: `Bearer ${match[1]}` } } })
  const { data, error } = await client.auth.getUser(match[1])
  if (error || !data.user) return Response.json({ error: "Authentication is required." }, { status: 401, headers: cors })
  return Response.json({ enabled }, { headers: { ...cors, "Cache-Control": "no-store" } })
})
