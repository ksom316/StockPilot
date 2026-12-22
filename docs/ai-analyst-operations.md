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
