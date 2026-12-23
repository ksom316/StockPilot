import { render, screen, within } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { beforeEach, describe, expect, it, vi } from "vitest"
import { TestBusinessProvider, createBusinessValue, testBusiness } from "@/test/auth-test-utils"

const mocks = vi.hoisted(() => ({ getAdvice: vi.fn(), useSnapshot: vi.fn(), checkAiAvailability: vi.fn() }))
vi.mock("@/features/opportunities/opportunity-service", () => ({ getOpportunityAdvice: mocks.getAdvice }))
vi.mock("@/features/analyst/analyst-service", () => ({ checkAiAvailability: mocks.checkAiAvailability }))
vi.mock("@/features/opportunities/opportunity-queries", () => ({ useOpportunitySnapshot: mocks.useSnapshot }))
import { OpportunitiesPage } from "./opportunities-page"
import { OpportunityDataError } from "@/features/opportunities/opportunity-types"

const signal = { signalId: "RESTOCK_DEMAND:20000000-0000-4000-8000-000000000001", type: "RESTOCK_DEMAND" as const, priority: "HIGH" as const, title: "Review replenishment", summary: "Recorded demand is present.", product: { id: "p1", name: "Item", sku: "SKU-1" }, observationPeriod: { startDate: "2026-08-01", endDate: "2026-08-30", completedBusinessDates: 30 }, comparisonPeriod: null, evidence: { recordedSalesQuantity: "6.000" }, limitations: ["Not a prediction."] }
const signalB = { ...signal, signalId: "SALES_MOMENTUM:20000000-0000-4000-8000-000000000002", type: "SALES_MOMENTUM" as const, title: "Review sales momentum", product: { ...signal.product, id: "p2", name: "Second item" } }
const data = { schemaVersion: 1 as const, module: "smart_insights" as const, disclaimer: "Recorded data only.", periods: { observation: signal.observationPeriod, comparison: signal.observationPeriod }, modules: {}, selection: { totalSignals: 2, returnedSignals: 2, truncated: false }, signals: [signal, signalB] }
function renderPage(role: "owner" | "manager" | "employee" | "cashier" = "owner") { return render(<TestBusinessProvider value={createBusinessValue({ business: testBusiness, role, enabledModules: ["smart_insights"] })}><OpportunitiesPage /></TestBusinessProvider>) }

describe("OpportunitiesPage", () => {
  beforeEach(() => { mocks.getAdvice.mockReset(); mocks.checkAiAvailability.mockReset().mockResolvedValue(true); mocks.useSnapshot.mockReturnValue({ data, isLoading: false, isError: false, refetch: vi.fn() }) })
  it("shows the global pause immediately on page load and disables both AI actions", async () => {
    mocks.checkAiAvailability.mockResolvedValue(false)
    renderPage()
    expect(await screen.findByText(/AI features are temporarily paused/i)).toBeInTheDocument()
    expect(screen.getAllByRole("button", { name: "Explain this signal" }).every((button) => (button as HTMLButtonElement).disabled)).toBe(true)
    expect(screen.getByRole("button", { name: "Explain All Signals" })).toBeDisabled()
    expect(mocks.getAdvice).not.toHaveBeenCalled()
    expect(screen.getAllByRole("article")).toHaveLength(2)
  })
  it("fails closed when platform AI availability cannot be checked", async () => {
    mocks.checkAiAvailability.mockRejectedValue(new Error("offline"))
    renderPage()
    expect(await screen.findByText(/AI availability could not be checked/i)).toBeInTheDocument()
    expect(screen.getAllByRole("button", { name: "Explain this signal" }).every((button) => (button as HTMLButtonElement).disabled)).toBe(true)
    expect(mocks.getAdvice).not.toHaveBeenCalled()
  })
  it("renders deterministic signals and does not call AI on load", () => { renderPage(); expect(screen.getByRole("heading", { name: "Business Opportunities" })).toBeInTheDocument(); expect(screen.getAllByText("HIGH priority")).toHaveLength(2); expect(screen.getAllByText("6.000")).toHaveLength(2); expect(mocks.getAdvice).not.toHaveBeenCalled() })
  it("calls Explain All only after an explicit click and prevents duplicate submission", async () => { const user = userEvent.setup(); mocks.getAdvice.mockImplementation(() => new Promise(() => undefined)); renderPage(); await screen.findByRole("button", { name: "Explain this signal", exact: true }); await user.click(screen.getByRole("button", { name: "Explain All Signals" })); expect(mocks.getAdvice).toHaveBeenCalledWith({ businessId: "business-1", signalIds: [signal.signalId, signalB.signalId] }); expect(screen.getByRole("button", { name: /preparing guidance/i })).toBeDisabled(); await user.click(screen.getByRole("button", { name: /preparing guidance/i })); expect(mocks.getAdvice).toHaveBeenCalledTimes(1) })
  it("disables both AI actions and keeps deterministic opportunities visible when the feature is disabled", async () => {
    const user = userEvent.setup()
    mocks.getAdvice.mockRejectedValue(new OpportunityDataError("AI explanations are temporarily unavailable.", "FEATURE_DISABLED", 503))
    renderPage()
    const articles = screen.getAllByRole("article")
    await user.click(within(articles[0]).getByRole("button", { name: "Explain this signal" }))
    expect(await screen.findByRole("status")).toHaveTextContent("AI explanations are temporarily unavailable.")
    expect(screen.getAllByRole("article")).toHaveLength(2)
    expect(screen.getAllByRole("button", { name: "Explain this signal" }).every((button) => (button as HTMLButtonElement).disabled)).toBe(true)
    expect(screen.getByRole("button", { name: "Explain All Signals" })).toBeDisabled()
    expect(screen.queryByText(/took too long/i)).not.toBeInTheDocument()
    expect(screen.queryByRole("button", { name: "Try again" })).not.toBeInTheDocument()
  })
  it("explains only the selected signal and keeps the other signal idle", async () => { const user = userEvent.setup(); mocks.getAdvice.mockImplementation(() => new Promise(() => undefined)); renderPage(); await screen.findByRole("button", { name: "Explain this signal", exact: true }); const articles = screen.getAllByRole("article"); await user.click(within(articles[0]).getByRole("button", { name: "Explain this signal" })); expect(mocks.getAdvice).toHaveBeenCalledWith({ businessId: "business-1", signalId: signal.signalId }); expect(within(articles[0]).getByRole("status")).toHaveTextContent(/preparing explanation/i); expect(within(articles[1]).queryByRole("status")).not.toBeInTheDocument(); expect(within(articles[1]).getByRole("button", { name: "Explain this signal" })).toBeEnabled() })
  it("shows an individual request failure only on its signal", async () => { const user = userEvent.setup(); mocks.getAdvice.mockRejectedValue(new Error("offline")); renderPage(); const articles = screen.getAllByRole("article"); await user.click(within(articles[0]).getByRole("button", { name: "Explain this signal" })); expect(await within(articles[0]).findByRole("alert")).toHaveTextContent(/could not be loaded/i); expect(within(articles[1]).queryByRole("alert")).not.toBeInTheDocument(); expect(within(articles[1]).getByRole("button", { name: "Explain this signal" })).toBeEnabled() })
  it("Explain All requests only unexplained signals and preserves successful individual results", async () => { const user = userEvent.setup(); mocks.getAdvice.mockImplementation(async (input: { signalId?: string; signalIds?: string[] }) => ({ requestId: "r1", summary: "All reviewed", overallLimitations: [], opportunities: (input.signalIds ?? [input.signalId!]).map((signalId) => ({ signalId, explanation: `Explanation ${signalId}`, suggestedActions: [], evidenceRefs: [], evidence: [], limitations: [] })) })); renderPage(); await screen.findByRole("button", { name: "Explain this signal", exact: true }); await user.click(screen.getAllByRole("button", { name: "Explain this signal" })[0]); await screen.findByText(`Explanation ${signal.signalId}`); await user.click(screen.getByRole("button", { name: "Explain All Signals" })); expect(mocks.getAdvice).toHaveBeenNthCalledWith(2, { businessId: "business-1", signalIds: [signalB.signalId] }); expect(await screen.findByText(`Explanation ${signalB.signalId}`)).toBeInTheDocument(); expect(screen.getByText("All reviewed")).toBeInTheDocument() })
  it("clears successful explanations after switching businesses", async () => { const user = userEvent.setup(); mocks.getAdvice.mockResolvedValue({ requestId: "r1", summary: "Grounded", overallLimitations: [], opportunities: [{ signalId: signal.signalId, explanation: "Business one explanation", suggestedActions: [], evidenceRefs: [], evidence: [], limitations: [] }] }); const view = renderPage(); await user.click(screen.getAllByRole("button", { name: "Explain this signal" })[0]); expect(await screen.findByText("Business one explanation")).toBeInTheDocument(); view.rerender(<TestBusinessProvider value={createBusinessValue({ business: { ...testBusiness, id: "business-2" }, role: "owner", enabledModules: ["smart_insights"] })}><OpportunitiesPage /></TestBusinessProvider>); expect(await screen.findAllByRole("button", { name: "Explain this signal" })).toHaveLength(2); expect(screen.queryByText("Business one explanation")).not.toBeInTheDocument() })
  it("shows an empty state and disables Explain All without deterministic opportunities", async () => { const user = userEvent.setup(); mocks.useSnapshot.mockReturnValue({ data: { ...data, signals: [], selection: { ...data.selection, totalSignals: 0, returnedSignals: 0 } }, isLoading: false, isError: false, refetch: vi.fn() }); renderPage(); expect(screen.getByText(/no eligible opportunities/i)).toBeInTheDocument(); expect(screen.getByText(/ai guidance becomes available when stockpilot identifies at least one deterministic opportunity/i)).toBeInTheDocument(); const button = screen.getByRole("button", { name: "Explain All Signals" }); expect(button).toBeDisabled(); await user.click(button); expect(mocks.getAdvice).not.toHaveBeenCalled() })
  it.each(["employee", "cashier"] as const)("does not render for %s", (role) => { renderPage(role); expect(screen.queryByRole("heading", { name: "Business Opportunities" })).not.toBeInTheDocument() })
  it("shows paused state and skips AI when Smart Insights is disabled", () => { render(<TestBusinessProvider value={createBusinessValue({ business: testBusiness, role: "owner", enabledModules: [] })}><OpportunitiesPage /></TestBusinessProvider>); expect(screen.getByRole("heading", { name: "Opportunities is paused" })).toBeInTheDocument(); expect(mocks.getAdvice).not.toHaveBeenCalled() })
})
