import { createClient } from "npm:@supabase/supabase-js@2.116.0"

const supabaseUrl = Deno.env.get("SUPABASE_URL") ?? ""
const anonKey = Deno.env.get("SUPABASE_ANON_KEY") ?? ""
const serviceId = Deno.env.get("EMAILJS_SERVICE_ID") ?? ""
const templateId = Deno.env.get("EMAILJS_TEMPLATE_ID") ?? ""
const publicKey = Deno.env.get("EMAILJS_PUBLIC_KEY") ?? ""
const siteUrl = Deno.env.get("SITE_URL") ?? ""
const allowedOrigins = new Set(
  (Deno.env.get("EMAIL_ALLOWED_ORIGINS") ?? "http://localhost:5173,http://127.0.0.1:5173")
    .split(",").map((value) => value.trim()).filter(Boolean),
)

function responseHeaders(origin: string | null) {
  return origin && allowedOrigins.has(origin)
    ? {
      "Access-Control-Allow-Origin": origin,
      "Access-Control-Allow-Headers": "authorization, content-type, apikey, x-client-info",
      "Access-Control-Allow-Methods": "POST, OPTIONS",
      "Vary": "Origin",
    }
    : {}
}

Deno.serve(async (request) => {
  const origin = request.headers.get("Origin")
  const cors = responseHeaders(origin)
  if (request.method === "OPTIONS") {
    return new Response(null, { status: origin && !allowedOrigins.has(origin) ? 403 : 204, headers: cors })
  }
  if (request.method !== "POST") return Response.json({ error: "Method not allowed." }, { status: 405, headers: cors })
  if (origin && !allowedOrigins.has(origin)) return Response.json({ error: "Origin is not allowed." }, { status: 403, headers: cors })

  const authorization = request.headers.get("Authorization") ?? ""
  const match = authorization.match(/^Bearer\s+([^\s]+)$/i)
  if (!match || !supabaseUrl || !anonKey) {
    return Response.json({ error: "Sign in before sending an invitation." }, { status: 401, headers: cors })
  }

  let body: { businessId?: unknown; invitationId?: unknown }
  try {
    body = await request.json()
  } catch {
    return Response.json({ error: "Invalid request." }, { status: 400, headers: cors })
  }
  if (typeof body.businessId !== "string" || typeof body.invitationId !== "string"
    || !/^[0-9a-f-]{36}$/i.test(body.businessId) || !/^[0-9a-f-]{36}$/i.test(body.invitationId)) {
    return Response.json({ error: "A valid invitation is required." }, { status: 400, headers: cors })
  }
  if (!serviceId || !templateId || !publicKey || !siteUrl) {
    return Response.json({ error: "Invitation email is not configured yet." }, { status: 503, headers: cors })
  }

  const client = createClient(supabaseUrl, anonKey, {
    auth: { persistSession: false, autoRefreshToken: false },
    global: { headers: { Authorization: `Bearer ${match[1]}` } },
  })
  const { data: authData, error: authError } = await client.auth.getUser(match[1])
  if (authError || !authData.user) {
    return Response.json({ error: "Your session has expired. Sign in again." }, { status: 401, headers: cors })
  }

  const { data: context, error: contextError } = await client.rpc("get_team_invitation_email_context", {
    p_business_id: body.businessId,
    p_invitation_id: body.invitationId,
  })
  if (contextError || !context || typeof context.email !== "string") {
    return Response.json({ error: "This invitation is no longer available to send." }, { status: 403, headers: cors })
  }

  const invitationUrl = new URL("/team/accept", siteUrl)
  invitationUrl.searchParams.set("invitationId", body.invitationId)
  const templateParams = {
    to_email: context.email,
    inviter_name: context.inviterName,
    business_name: context.businessName,
    invited_role: context.role,
    invitation_url: invitationUrl.toString(),
    expires_at: new Intl.DateTimeFormat("en", { dateStyle: "medium" }).format(new Date(context.expiresAt)),
  }

  let emailResponse: Response
  try {
    emailResponse = await fetch("https://api.emailjs.com/api/v1.0/email/send", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ service_id: serviceId, template_id: templateId, user_id: publicKey, template_params: templateParams }),
    })
  } catch (error) {
    console.error("Could not reach EmailJS", error instanceof Error ? error.message : "Unknown network error")
    return Response.json({ error: "The invitation was created, but the email service could not be reached. Try sending it again." }, { status: 502, headers: cors })
  }
  if (!emailResponse.ok) {
    const providerBody = (await emailResponse.text()).replace(/[\\w.+-]+@[\\w.-]+\\.[A-Za-z]{2,}/g, "[email]").replace(/[\\r\\n\\t]+/g, " ").slice(0, 300)
    console.error("EmailJS rejected invitation email", {
      status: emailResponse.status,
      statusText: emailResponse.statusText,
      providerMessage: providerBody,
    })
    return Response.json({
      error: "EmailJS rejected the invitation email.",
      providerStatus: emailResponse.status,
      providerMessage: providerBody || emailResponse.statusText || "No details were returned.",
    }, { status: 502, headers: cors })
  }

  return Response.json({ sent: true }, { headers: { ...cors, "Cache-Control": "no-store" } })
})
