# AI Analyst operations

AI Analyst uses a paid OpenRouter model. The model is selected independently from Opportunity Advisor so the two features can be configured and paused separately.

## Required Supabase Edge Function secrets

Set these on the Basis Supabase project:

```powershell
supabase secrets set OPENROUTER_API_KEY=your_openrouter_key AI_ANALYST_ENABLED=true AI_ANALYST_MODEL=google/gemini-3.1-flash-lite --project-ref gjbnsponctwoknlvfawx
```

The API key is only read by the Edge Function. It must never be added to Vite variables or exposed to the browser.

If `AI_ANALYST_MODEL` is omitted, the function defaults to `google/gemini-3.1-flash-lite`. The model supports structured JSON output. OpenRouter currently lists standard pricing at $0.25 per million input tokens and $1.50 per million output tokens; provider pricing can change.

## Global kill switch

To pause AI Analyst for every workspace:

```powershell
supabase secrets set AI_ANALYST_ENABLED=false --project-ref gjbnsponctwoknlvfawx
```

To turn it back on:

```powershell
supabase secrets set AI_ANALYST_ENABLED=true --project-ref gjbnsponctwoknlvfawx
```

The function fails closed: any value other than the exact string `true`, including a missing secret, disables AI Analyst. The switch is checked after authentication and before loading business context, reserving quota, or calling OpenRouter. Paused requests return `AI_ANALYST_DISABLED` and do not consume AI quota.

After merging and deploying the Edge Function code, secret changes can be applied with the commands above. No frontend build-time variable is used for this control.


## Global AI pause and page availability

The `AI_ANALYST_ENABLED` Edge Function secret is the shared global switch for AI Analyst and Business Opportunities AI explanations. Set it to the exact string `true` to enable both features; any other value, including an unset secret, disables both.

```sh
supabase secrets set AI_ANALYST_ENABLED=false --project-ref gjbnsponctwoknlvfawx
supabase secrets set AI_ANALYST_ENABLED=true --project-ref gjbnsponctwoknlvfawx
```

Both pages check the authenticated `ai-availability` Edge Function when they open. This endpoint only reads the shared switch; it does not load business data, call the AI provider, or reserve quota. If the check fails, the pages fail closed and keep AI actions unavailable.

Deploy the availability endpoint and the updated Opportunity Advisor after merging:

```sh
supabase functions deploy ai-availability --project-ref gjbnsponctwoknlvfawx
supabase functions deploy opportunity-advisor --project-ref gjbnsponctwoknlvfawx
```
