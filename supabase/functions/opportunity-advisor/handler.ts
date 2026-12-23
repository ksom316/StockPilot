import { AnalystError, asAnalystError, type ErrorCode, type ProviderDiagnostics } from "../ai-analyst/errors.ts"
import { buildOpportunityEvidence, boundedAdvisorContext, hydrateOpportunityEvidence, signalById } from "./evidence.ts"
import { buildOpportunityProviderInput } from "./grounding.ts"
import { parseAdvisorRequest, validateOpportunityContext, validateProviderResponse, type AdvisorResponse } from "./contract.ts"
import type { AiProvider, AnalystProviderResult } from "../ai-analyst/provider.ts"

export interface AdvisorCompletionMetadata { status: "succeeded" | "failed"; errorCategory: ErrorCode | null; provider: string | null; model: string | null; inputTokens: number | null; outputTokens: number | null; latencyMs: number | null }
export interface AdvisorDependencies { provider: AiProvider; authenticate(token: string, signal?: AbortSignal): Promise<string>; getOpportunities(token: string, businessId: string, signal?: AbortSignal): Promise<unknown>; reserveQuota(userId: string, businessId: string, requestId: string, signal?: AbortSignal): Promise<"RESERVED" | "USER_HOURLY_LIMIT" | "BUSINESS_DAILY_LIMIT">; completeUsage(userId: string, requestId: string, metadata: AdvisorCompletionMetadata, signal?: AbortSignal): Promise<void>; log(event: Record<string, unknown>): void }
const headers = { "Content-Type": "application/json", "Cache-Control": "no-store" }
function cors(origin: string | null, allowed: Set<string>): Record<string, string> { return origin && allowed.has(origin) ? { "Access-Control-Allow-Origin": origin, "Access-Control-Allow-Headers": "authorization, content-type, apikey, x-client-info", "Access-Control-Allow-Methods": "POST, OPTIONS", Vary: "Origin" } : {} }
function json(status: number, body: unknown, extra: Record<string, string>) { return new Response(JSON.stringify(body), { status, headers: { ...headers, ...extra } }) }
function token(request: Request): string { const match = request.headers.get("Authorization")?.match(/^Bearer\s+([^\s]+)$/i); if (!match) throw new AnalystError(401, "UNAUTHENTICATED", "Authentication is required."); return match[1] }
function failure(error: AnalystError, result?: AnalystProviderResult): AdvisorCompletionMetadata { const categories: ErrorCode[] = ["INVALID_PROVIDER_RESPONSE", "PROVIDER_UNAVAILABLE", "PROVIDER_TIMEOUT", "INTERNAL_ERROR"]; return { status: "failed", errorCategory: categories.includes(error.code) ? error.code : "INTERNAL_ERROR", provider: result?.provider ?? "openrouter", model: result?.model ?? null, inputTokens: result?.usage.inputTokens ?? null, outputTokens: result?.usage.outputTokens ?? null, latencyMs: result?.latencyMs ?? null } }
function diagnosticFields(diagnostics?: ProviderDiagnostics) {
  if (!diagnostics) return {}
  return {
    ...(diagnostics.failureStage ? { failureStage: diagnostics.failureStage } : {}),
    ...(diagnostics.configuredModel ? { configuredModel: diagnostics.configuredModel } : {}),
    ...(diagnostics.returnedModel ? { returnedModel: diagnostics.returnedModel } : {}),
    ...(diagnostics.finishReason ? { finishReason: diagnostics.finishReason } : {}),
    ...(diagnostics.httpStatus !== undefined ? { httpStatus: diagnostics.httpStatus } : {}),
  }
}
function failureDiagnostics(error: AnalystError, result?: AnalystProviderResult): ProviderDiagnostics | undefined {
  if (error.code !== "INVALID_PROVIDER_RESPONSE") return undefined
  return { ...(result?.diagnostics ?? {}), ...(error.diagnostics ?? {}) }
}

const REQUEST_DEADLINE_MS = 55_000
const CLEANUP_TIMEOUT_MS = 3_000
const STAGE_TIMEOUTS = { request_body: 5_000, authentication: 7_000, opportunities_rpc: 10_000, quota_reservation: 7_000, openrouter: 20_000, response_validation: 2_000, usage_completion: 7_000 } as const
type StageName = keyof typeof STAGE_TIMEOUTS
class StageTimeoutError extends Error { constructor(readonly stage: StageName | "request_deadline" | "client_cancellation") { super("request stage timed out") } }
function combineSignals(signals: AbortSignal[]) {
  const controller = new AbortController()
  const listeners = new Map<AbortSignal, () => void>()
  for (const signal of signals) {
    const abort = () => controller.abort(signal.reason)
    if (signal.aborted) abort()
    else { signal.addEventListener("abort", abort, { once: true }); listeners.set(signal, abort) }
  }
  return { signal: controller.signal, dispose() { for (const [signal, listener] of listeners) signal.removeEventListener("abort", listener) } }
}
function timeoutError(stage: StageTimeoutError) {
  if (stage.stage === "client_cancellation") return new AnalystError(499, "INTERNAL_ERROR", "The Opportunity Advisor request was cancelled.")
  return stage.stage === "openrouter"
    ? new AnalystError(504, "PROVIDER_TIMEOUT", "The AI provider timed out.")
    : new AnalystError(504, "INTERNAL_ERROR", "The Opportunity Advisor request timed out.")
}

export function createOpportunityAdvisorHandler(dependencies: AdvisorDependencies, allowedOrigins: Set<string>, timeoutOptions: { enabled?: boolean; requestDeadlineMs?: number; cleanupTimeoutMs?: number; stageTimeouts?: Partial<Record<StageName, number>> } = {}) {
  const requestDeadlineMs = timeoutOptions.requestDeadlineMs ?? REQUEST_DEADLINE_MS
  const cleanupTimeoutMs = timeoutOptions.cleanupTimeoutMs ?? CLEANUP_TIMEOUT_MS
  const stageTimeouts = { ...STAGE_TIMEOUTS, ...timeoutOptions.stageTimeouts }
  return async (request: Request): Promise<Response> => {
    const requestId = crypto.randomUUID(); const origin = request.headers.get("Origin"); const allowedCors = cors(origin, allowedOrigins)
    if (request.method === "OPTIONS") return origin && !allowedOrigins.has(origin) ? new Response(null, { status: 403 }) : new Response(null, { status: 204, headers: allowedCors })
    if (origin && !allowedOrigins.has(origin)) return json(403, { requestId, error: { code: "ACCESS_DENIED", message: "Origin is not allowed." } }, allowedCors)
    let userId: string | null = null; let reserved = false; let reservationAttempted = false; let providerResult: AnalystProviderResult | undefined
    const requestController = new AbortController()
    let deadlineReached = false
    const deadlineTimer = setTimeout(() => { deadlineReached = true; requestController.abort() }, requestDeadlineMs)
    const onClientAbort = () => requestController.abort()
    if (request.signal.aborted) onClientAbort()
    else request.signal.addEventListener("abort", onClientAbort, { once: true })
    const runStage = async <T>(stage: StageName, operation: (signal: AbortSignal) => Promise<T>): Promise<T> => {
      const started = Date.now()
      dependencies.log({ requestId, event: "stage_started", stage })
      const stageController = new AbortController()
      const stageTimer = setTimeout(() => stageController.abort(), stageTimeouts[stage])
      const combined = combineSignals([requestController.signal, stageController.signal])
      let stageTimedOut = false
      const stageTimeout = new Promise<never>((_, reject) => {
        const fail = () => {
          if (requestController.signal.aborted) reject(new StageTimeoutError(deadlineReached ? "request_deadline" : "client_cancellation"))
          else { stageTimedOut = true; reject(new StageTimeoutError(stage)) }
        }
        if (combined.signal.aborted) fail()
        else combined.signal.addEventListener("abort", fail, { once: true })
      })
      try {
        const value = await Promise.race([operation(combined.signal), stageTimeout])
        dependencies.log({ requestId, event: "stage_completed", stage, durationMs: Date.now() - started })
        return value
      } catch (error) {
        const stageError = error instanceof StageTimeoutError ? error : undefined
        dependencies.log({ requestId, event: "stage_failed", stage, durationMs: Date.now() - started, outcome: stageError ? (stageTimedOut ? "stage_timeout" : stageError.stage) : error instanceof AnalystError && error.code === "PROVIDER_TIMEOUT" ? "provider_timeout" : "error" })
        if (stageError) throw timeoutError(stageError)
        throw error
      } finally {
        clearTimeout(stageTimer)
        combined.dispose()
      }
    }
    try {
      if (request.method !== "POST") throw new AnalystError(400, "INVALID_REQUEST", "Only POST requests are supported.")
      let body: unknown
      try { body = await runStage("request_body", async () => await request.json()) }
      catch (error) {
        if (error instanceof AnalystError) throw error
        throw new AnalystError(400, "INVALID_REQUEST", "Request body must be valid JSON.")
      }
      const input = parseAdvisorRequest(body); const authToken = token(request); userId = await runStage("authentication", (signal) => dependencies.authenticate(authToken, signal))
      if (timeoutOptions.enabled !== true) throw new AnalystError(503, "FEATURE_DISABLED", "AI features are temporarily paused by the Basis team.")
      const context = validateOpportunityContext(await runStage("opportunities_rpc", (signal) => dependencies.getOpportunities(authToken, input.businessId, signal)))
      if (input.signalId && !signalById(context, input.signalId)) throw new AnalystError(400, "INVALID_REQUEST", "signalId is not present in deterministic opportunities.")
      if (input.signalIds?.some((id) => !signalById(context, id))) throw new AnalystError(400, "INVALID_REQUEST", "signalIds must be present in deterministic opportunities.")
      const bounded = boundedAdvisorContext(context, input.signalId, input.signalIds); const registry = buildOpportunityEvidence(bounded)
      dependencies.provider.assertConfigured()
      reservationAttempted = true
      const reservation = await runStage("quota_reservation", (signal) => dependencies.reserveQuota(userId!, input.businessId, requestId, signal))
      reservationAttempted = false
      if (reservation !== "RESERVED") throw new AnalystError(429, "RATE_LIMITED", "AI Opportunity Advisor request limit reached. Try again later.")
      reserved = true
      providerResult = await runStage("openrouter", (signal) => dependencies.provider.analyze(buildOpportunityProviderInput(bounded, input.focus, [...registry.keys()]), signal))
      const validationStarted = Date.now(); dependencies.log({ requestId, event: "stage_started", stage: "response_validation" })
      let providerResponse: ReturnType<typeof validateProviderResponse>
      let opportunities: AdvisorResponse["opportunities"]
      try {
        providerResponse = validateProviderResponse(providerResult.response)
        const returned = new Set<string>()
        opportunities = providerResponse.opportunities.map((opportunity) => {
          if (returned.has(opportunity.signalId)) throw new AnalystError(502, "INVALID_PROVIDER_RESPONSE", "The AI provider returned a duplicate opportunity signal.", { ...(providerResult?.diagnostics ?? {}), failureStage: "advisor_duplicate_signal_id" })
          returned.add(opportunity.signalId)
          if (!signalById(bounded, opportunity.signalId)) throw new AnalystError(502, "INVALID_PROVIDER_RESPONSE", "The AI provider returned an unknown opportunity signal.", { ...(providerResult?.diagnostics ?? {}), failureStage: "advisor_unknown_signal_id" })
          try { return { ...opportunity, evidence: hydrateOpportunityEvidence(opportunity.evidenceRefs, opportunity.signalId, registry) } }
          catch { throw new AnalystError(502, "INVALID_PROVIDER_RESPONSE", "The AI provider returned an unsupported evidence reference.", { ...(providerResult?.diagnostics ?? {}), failureStage: "advisor_invalid_evidence_reference" }) }
        }).sort((left, right) => bounded.signals.findIndex((signal) => signal.signalId === left.signalId) - bounded.signals.findIndex((signal) => signal.signalId === right.signalId))
      } catch (caught) {
        const error = asAnalystError(caught)
        dependencies.log({ requestId, event: "stage_failed", stage: "response_validation", durationMs: Date.now() - validationStarted, outcome: error.code })
        if (error.code === "INVALID_PROVIDER_RESPONSE") {
          throw new AnalystError(error.status, error.code, error.message, {
            ...(providerResult.diagnostics ?? {}), ...(error.diagnostics ?? {}),
            failureStage: error.diagnostics?.failureStage ?? "advisor_schema_invalid",
          })
        }
        throw caught
      }
      const validationDurationMs = Date.now() - validationStarted
      if (validationDurationMs >= stageTimeouts.response_validation) {
        dependencies.log({ requestId, event: "stage_failed", stage: "response_validation", durationMs: validationDurationMs, outcome: "stage_timeout" })
        throw timeoutError(new StageTimeoutError("response_validation"))
      }
      dependencies.log({ requestId, event: "stage_completed", stage: "response_validation", durationMs: validationDurationMs })
      await runStage("usage_completion", (signal) => dependencies.completeUsage(userId!, requestId, { status: "succeeded", errorCategory: null, provider: providerResult!.provider, model: providerResult!.model, inputTokens: providerResult!.usage.inputTokens, outputTokens: providerResult!.usage.outputTokens, latencyMs: providerResult!.latencyMs }, signal))
      const response: AdvisorResponse = { requestId, summary: providerResponse.summary, opportunities, overallLimitations: providerResponse.overallLimitations }
      dependencies.log({ requestId, result: "succeeded", provider: providerResult.provider, model: providerResult.model, latencyMs: providerResult.latencyMs, inputTokens: providerResult.usage.inputTokens, outputTokens: providerResult.usage.outputTokens, ...diagnosticFields(providerResult.diagnostics) })
      return json(200, response, allowedCors)
    } catch (caught) {
      const error = asAnalystError(caught)
      if ((reserved || reservationAttempted) && userId) {
        const cleanupController = new AbortController()
        let cleanupTimer: ReturnType<typeof setTimeout> | undefined
        try {
          await Promise.race([
            dependencies.completeUsage(userId, requestId, failure(error, providerResult), cleanupController.signal),
            new Promise<never>((_resolve, reject) => { cleanupTimer = setTimeout(() => { cleanupController.abort(); reject(new Error("cleanup timed out")) }, cleanupTimeoutMs) }),
          ])
          dependencies.log({ requestId, event: "reservation_cleanup", outcome: "failed_recorded" })
        } catch {
          dependencies.log({ requestId, event: "reservation_cleanup", outcome: "uncertain" })
        } finally { if (cleanupTimer) clearTimeout(cleanupTimer) }
      }
      dependencies.log({ requestId, result: "failed", errorCategory: error.code, ...diagnosticFields(failureDiagnostics(error, providerResult)) })
      return json(error.status, { requestId, error: { code: error.code, message: error.message } }, allowedCors)
    } finally {
      clearTimeout(deadlineTimer)
      request.signal.removeEventListener("abort", onClientAbort)
    }
  }
}
export function mapOpportunityContextError(error: { code?: string; message?: string }): AnalystError {
  if (error.code === "42501" && error.message === "Smart Insights is not enabled for this business") return new AnalystError(403, "MODULE_DISABLED", "Smart Insights is not enabled for this business.")
  if (error.code === "42501") return new AnalystError(403, "ACCESS_DENIED", "You do not have access to Business Opportunities for this business.")
  return new AnalystError(500, "INTERNAL_ERROR", "The opportunity context could not be loaded.")
}
