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
  let stage = "request_received"
  const origin = request.headers.get("Origin")
  const cors = responseHeaders(origin)

  try {
    console.info("send-team-invitation checkpoint", { stage, method: request.method })

    if (request.method === "OPTIONS") {
      stage = "cors_preflight"
      return new Response(null, { status: origin && !allowedOrigins.has(origin) ? 403 : 204, headers: cors })
    }
    if (request.method !== "POST") {
      stage = "method_validation"
      return Response.json({ error: "Method not allowed." }, { status: 405, headers: cors })
    }
    if (origin && !allowedOrigins.has(origin)) {
      stage = "origin_validation"
      return Response.json({ error: "Origin is not allowed." }, { status: 403, headers: cors })
    }

    stage = "authentication_header"
    const authorization = request.headers.get("Authorization") ?? ""
    const match = authorization.match(/^Bearer\\s+([^\\s]+)$/i)
    if (!match || !supabaseUrl || !anonKey) {
      return Response.json({ error: "Sign in before sending an invitation." }, { status: 401, headers: cors })
    }

    stage = "parse_request_body"
    let body: { businessId?: unknown; invitationId?: unknown }
    try {
      body = await request.json()
    } catch {
      console.warn("send-team-invitation rejected invalid JSON body")
      return Response.json({ error: "Invalid request." }, { status: 400, headers: cors })
    }
    if (typeof body.businessId !== "string" || typeof body.invitationId !== "string"
      || !/^[0-9a-f-]{36}$/i.test(body.businessId) || !/^[0-9a-f-]{36}$/i.test(body.invitationId)) {
      return Response.json({ error: "A valid invitation is required." }, { status: 400, headers: cors })
    }

    stage = "email_configuration"
    if (!serviceId || !templateId || !publicKey || !siteUrl) {
      console.error("send-team-invitation configuration is incomplete", {
        hasServiceId: Boolean(serviceId),
        hasTemplateId: Boolean(templateId),
        hasPublicKey: Boolean(publicKey),
        hasSiteUrl: Boolean(siteUrl),
      })
      return Response.json({ error: "Invitation email is not configured yet." }, { status: 503, headers: cors })
    }

    stage = "create_supabase_client"
    const client = createClient(supabaseUrl, anonKey, {
      auth: { persistSession: false, autoRefreshToken: false },
      global: { headers: { Authorization: `Bearer ${match[1]}` } },
    })

    stage = "verify_user"
    console.info("send-team-invitation checkpoint", { stage })
    const { data: authData, error: authError } = await client.auth.getUser(match[1])
    if (authError || !authData.user) {
      console.warn("send-team-invitation user verification failed", {
        hasError: Boolean(authError),
        errorName: authError?.name ?? null,
        errorMessage: authError?.message?.slice(0, 200) ?? null,
      })
      return Response.json({ error: "Your session has expired. Sign in again." }, { status: 401, headers: cors })
    }

    stage = "load_invitation_context"
    console.info("send-team-invitation checkpoint", { stage })
    const { data: context, error: contextError } = await client.rpc("get_team_invitation_email_context", {
      p_business_id: body.businessId,
      p_invitation_id: body.invitationId,
    })
    if (contextError || !context || typeof context.email !== "string") {
      console.warn("send-team-invitation context lookup failed", {
        hasError: Boolean(contextError),
        errorCode: contextError?.code ?? null,
        errorMessage: contextError?.message?.slice(0, 250) ?? null,
        hasContext: Boolean(context),
        contextIsArray: Array.isArray(context),
        contextKeys: context && typeof context === "object" ? Object.keys(context).slice(0, 12) : [],
      })
      return Response.json({ error: "This invitation is no longer available to send." }, { status: 403, headers: cors })
    }

    stage = "build_email_template"
    console.info("send-team-invitation checkpoint", { stage })
    const invitationUrl = new URL("/team/accept", siteUrl)
    invitationUrl.searchParams.set("invitationId", body.invitationId)
    const expiryDate = new Date(context.expiresAt)
    if (Number.isNaN(expiryDate.getTime())) {
      throw new Error("Invitation context contains an invalid expiry date.")
    }
    const templateParams = {
      to_email: context.email,
      inviter_name: context.inviterName,
      business_name: context.businessName,
      invited_role: context.role,
      invitation_url: invitationUrl.toString(),
      expires_at: new Intl.DateTimeFormat("en", { dateStyle: "medium" }).format(expiryDate),
    }

    stage = "send_emailjs_request"
    console.info("send-team-invitation checkpoint", { stage })
    const emailResponse = await fetch("https://api.emailjs.com/api/v1.0/email/send", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ service_id: serviceId, template_id: templateId, user_id: publicKey, template_params: templateParams }),
    })

    stage = "read_emailjs_response"
    const providerBody = (await emailResponse.text())
      .replace(/[\\w.+-]+@[\\w.-]+\\.[A-Za-z]{2,}/g, "[email]")
      .replace(/[\\r\\n\\t]+/g, " ")
      .slice(0, 300)
    if (!emailResponse.ok) {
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

    console.info("send-team-invitation completed", { stage: "success", providerStatus: emailResponse.status })
    return Response.json({ sent: true }, { headers: { ...cors, "Cache-Control": "no-store" } })
  } catch (error) {
    const details = error instanceof Error
      ? { name: error.name, message: error.message.slice(0, 300), stack: error.stack?.slice(0, 1200) ?? null }
      : { name: "UnknownError", message: String(error).slice(0, 300), stack: null }
    console.error("send-team-invitation failed unexpectedly", { stage, ...details })
    return Response.json({
      error: "The invitation email could not be sent because the server encountered an unexpected error.",
      stage,
    }, { status: 500, headers: cors })
  }
})
