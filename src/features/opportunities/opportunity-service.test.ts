import { beforeEach, describe, expect, it, vi } from "vitest"

const mocks = vi.hoisted(() => ({ rpc: vi.fn(), invoke: vi.fn() }))
vi.mock("@/lib/supabase", () => ({ supabase: { rpc: mocks.rpc, functions: { invoke: mocks.invoke } } }))

import { fetchOpportunitySnapshot, getOpportunityAdvice, parseOpportunitySnapshot } from "./opportunity-service"

const signal = { signalId: "RESTOCK_DEMAND:20000000-0000-4000-8000-000000000001", type: "RESTOCK_DEMAND", priority: "HIGH", title: "Review replenishment", summary: "Recorded demand is present.", product: { id: "20000000-0000-4000-8000-000000000001", name: "Item", sku: "SKU-1" }, observationPeriod: { startDate: "2026-08-01", endDate: "2026-08-30", completedBusinessDates: 30 }, comparisonPeriod: null, evidence: { recordedSalesQuantity: "6.000" }, limitations: ["Not a prediction."] }
const snapshot = { schemaVersion: 1, module: "smart_insights", disclaimer: "Recorded data only.", periods: { observation: { startDate: "2026-08-01", endDate: "2026-08-30", completedBusinessDates: 30 }, comparison: { startDate: "2026-07-02", endDate: "2026-07-31", completedBusinessDates: 30 } }, modules: { sales: "AVAILABLE" }, selection: { totalSignals: 1, returnedSignals: 1, truncated: false }, signals: [signal] }

describe("opportunity service", () => {
  beforeEach(() => { mocks.rpc.mockReset(); mocks.invoke.mockReset() })
  it("preserves deterministic priority and exact evidence strings", () => { expect(parseOpportunitySnapshot(snapshot).signals[0]).toMatchObject({ priority: "HIGH", evidence: { recordedSalesQuantity: "6.000" } }) })
  it("shows the No Recorded Sales explanation in everyday language", () => {
    const signalWithNoSales = { ...signal, summary: "Stock is on hand with no Recorded Sales in the completed observation period.", limitations: ["No Recorded Sales is not proof that stock cannot sell; activity outside StockPilot is unavailable."] }
    const parsed = parseOpportunitySnapshot({ ...snapshot, signals: [signalWithNoSales] }).signals[0]
    expect(parsed.summary).toBe("Stock is available, but no sales were recorded during this period.")
    expect(parsed.limitations).toEqual(["No sales were recorded in StockPilot during this period. Customers may still be buying it elsewhere."])
  })
  it("uses the Phase 11A RPC and Phase 11B function contracts", async () => { mocks.rpc.mockResolvedValue({ data: snapshot, error: null }); mocks.invoke.mockResolvedValue({ data: { requestId: "r1", summary: "Grounded", opportunities: [], overallLimitations: [] }, error: null }); await fetchOpportunitySnapshot("business-1"); await getOpportunityAdvice({ businessId: "business-1", signalId: signal.signalId }); expect(mocks.rpc).toHaveBeenCalledWith("get_business_opportunities", { p_business_id: "business-1" }); expect(mocks.invoke).toHaveBeenCalledWith("opportunity-advisor", { body: { businessId: "business-1", signalId: signal.signalId }, timeout: 60_000 }) })
  it("accepts the deployed Edge Function response for an individual explanation", async () => {
    const response = { requestId: "r1", summary: "Grounded", opportunities: [{ signalId: signal.signalId, explanation: "Recorded demand needs review.", suggestedActions: ["Check replenishment timing."], evidenceRefs: [`${signal.signalId}.evidence.recordedSalesQuantity`], limitations: ["Not a forecast."], evidence: [{ id: `${signal.signalId}.evidence.recordedSalesQuantity`, signalId: signal.signalId, label: "recordedSalesQuantity", value: "6.000" }] }], overallLimitations: ["Based on recorded StockPilot data."] }
    mocks.invoke.mockResolvedValue({ data: response, error: null })
    await expect(getOpportunityAdvice({ businessId: "business-1", signalId: signal.signalId })).resolves.toMatchObject({ opportunities: [{ signalId: signal.signalId, evidence: [{ value: "6.000" }] }] })
  })
  it("retries Explain All with the legacy request shape only when the Edge Function rejects signalIds as unsupported", async () => {
    const legacyResponse = { requestId: "r2", summary: "Grounded", opportunities: [{ signalId: signal.signalId, explanation: "Recorded demand needs review.", suggestedActions: [], evidenceRefs: [], limitations: [], evidence: [] }], overallLimitations: [] }
    mocks.invoke.mockResolvedValueOnce({ data: null, error: { context: new Response(JSON.stringify({ error: { code: "INVALID_REQUEST", message: "Request body contains unsupported fields." } }), { status: 400 }) } })
    mocks.invoke.mockResolvedValueOnce({ data: legacyResponse, error: null })
    await expect(getOpportunityAdvice({ businessId: "business-1", signalIds: [signal.signalId] })).resolves.toMatchObject({ opportunities: [{ signalId: signal.signalId }] })
    expect(mocks.invoke).toHaveBeenNthCalledWith(1, "opportunity-advisor", { body: { businessId: "business-1", signalIds: [signal.signalId] }, timeout: 60_000 })
    expect(mocks.invoke).toHaveBeenNthCalledWith(2, "opportunity-advisor", { body: { businessId: "business-1" }, timeout: 60_000 })
  })
  it("normalizes representative quota errors", async () => { mocks.invoke.mockResolvedValue({ data: null, error: { context: new Response(JSON.stringify({ error: { code: "RATE_LIMITED" } }), { status: 429 }) } }); await expect(getOpportunityAdvice({ businessId: "business-1" })).rejects.toMatchObject({ code: "RATE_LIMITED", status: 429, message: expect.stringContaining("limits") }) })
})
