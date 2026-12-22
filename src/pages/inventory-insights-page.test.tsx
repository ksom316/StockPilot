import { render, screen } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { MemoryRouter } from "react-router-dom"
import { beforeEach, describe, expect, it, vi } from "vitest"

import { createBusinessValue, testBusiness, testMembership, TestBusinessProvider } from "@/test/auth-test-utils"

const queryMocks = vi.hoisted(() => ({ useSnapshot: vi.fn(), useUpdateRestockDays: vi.fn(), useUpdateSalesWindow: vi.fn() }))
vi.mock("@/features/smart-inventory/smart-inventory-queries", () => ({
  SMART_INVENTORY_PAGE_SIZE: 2,
  useSmartInventorySnapshot: queryMocks.useSnapshot,
  useUpdateSmartInventoryRestockDays: queryMocks.useUpdateRestockDays,
  useUpdateSmartInventorySalesWindow: queryMocks.useUpdateSalesWindow,
}))

import { InventoryInsightsPage } from "@/pages/inventory-insights-page"

const product = (overrides: Record<string, unknown> = {}) => ({
  productId: "product-1",
  productName: "Coffee Beans",
  productSku: "COF-1",
  stock: { currentQuantity: "4.500", lowStockThreshold: "5.000", state: "LOW_STOCK", reorderAttention: true },
  salesObservation: { enabled: true, eligibleMonths: 1, completeWindow: true, contextCode: "RECORDED_SALES_OBSERVED", recordedSalesQuantity: "12.000", distinctSaleDates: 6, averageRecordedQuantityPerDay: "0.40000000000000000000" },
  daysOfStock: { status: "ESTIMATE_AVAILABLE", unavailableReason: null, estimatedDays: "9.8765" },
  inventoryMovementObservation: { eligibleMonths: 1, completeWindow: true, contextCode: "RECORDED_INVENTORY_MOVEMENTS_OBSERVED", movementCount: 2, netMovementQuantity: "-0.500" },
  ...overrides,
})

const snapshot = (products = [product()]) => ({
  businessId: testBusiness.id,
  timezone: "UTC",
  asOfDate: "2026-09-22",
  restockWarningDays: 7,
  salesWindowMonths: 1,
  window: { startDate: "2026-08-01", endDateExclusive: "2026-09-01", completedBusinessMonths: 1 },
  modules: { smartInsightsEnabled: true, salesEnabled: true },
  pagination: { page: 1, pageSize: 2, totalItems: products.length, totalPages: 1 },
  products,
})

function renderPage(overrides: Partial<Parameters<typeof createBusinessValue>[0]> = {}) {
  return render(<TestBusinessProvider value={createBusinessValue({ business: testBusiness, membership: testMembership, role: "owner", enabledModules: ["smart_insights"], onboardingRequired: false, ...overrides })}><MemoryRouter><InventoryInsightsPage /></MemoryRouter></TestBusinessProvider>)
}

describe("Smart Inventory experience", () => {
  beforeEach(() => {
    vi.clearAllMocks()
    queryMocks.useSnapshot.mockReturnValue({ data: snapshot(), isLoading: false, isError: false, isFetching: false, refetch: vi.fn() })
    queryMocks.useUpdateRestockDays.mockReturnValue({ mutate: vi.fn(), isPending: false, isError: false, isSuccess: false })
    queryMocks.useUpdateSalesWindow.mockReturnValue({ mutate: vi.fn(), isPending: false, isError: false, isSuccess: false })
  })


  it("lets owners configure the sales-based restock warning window", async () => {
    const user = userEvent.setup()
    const mutate = vi.fn()
    queryMocks.useUpdateRestockDays.mockReturnValue({ mutate, isPending: false, isError: false, isSuccess: false })
    renderPage()
    expect(screen.getByText(/Restock warning: 7 days/)).toBeInTheDocument()
    await user.clear(screen.getByRole("spinbutton", { name: "Restock warning days" }))
    await user.type(screen.getByRole("spinbutton", { name: "Restock warning days" }), "14")
    await user.click(screen.getByRole("button", { name: "Save setting" }))
    expect(mutate).toHaveBeenCalledWith(14)
  })

  it("shows factual stock, Recorded Sales, estimate, and explanation text", () => {
    renderPage()
    expect(screen.getByRole("heading", { name: "Smart Inventory" })).toBeInTheDocument()
    expect(screen.getAllByText("Low Stock").length).toBeGreaterThan(0)
    expect(screen.getByText("12 units recorded in Sales across 6 Sales dates during the last 1 completed month.")).toBeInTheDocument()
    expect(screen.getByText("9.9 days")).toBeInTheDocument()
    expect(screen.getByText(/at or below the stock threshold of 5\./i)).toBeInTheDocument()
  })

  it("renders all factual stock states and backend contexts without inventing classifications", () => {
    const products = [
      product(),
      product({ productId: "product-2", productName: "Out Product", stock: { currentQuantity: "0.000", lowStockThreshold: "0.000", state: "OUT_OF_STOCK", reorderAttention: true }, salesObservation: { enabled: true, eligibleMonths: 1, completeWindow: true, contextCode: "NO_RECORDED_SALES", recordedSalesQuantity: "0.000", distinctSaleDates: 0, averageRecordedQuantityPerDay: null }, daysOfStock: { status: "DAYS_ESTIMATE_UNAVAILABLE", unavailableReason: "OUT_OF_STOCK", estimatedDays: null } }),
      product({ productId: "product-3", productName: "New Product", stock: { currentQuantity: "8.250", lowStockThreshold: "2.000", state: "IN_STOCK", reorderAttention: false }, salesObservation: { enabled: true, eligibleMonths: 0, completeWindow: false, contextCode: "NO_ELIGIBLE_SALES", recordedSalesQuantity: "1.250", distinctSaleDates: 0, averageRecordedQuantityPerDay: null }, daysOfStock: { status: "DAYS_ESTIMATE_UNAVAILABLE", unavailableReason: "INSUFFICIENT_HISTORY", estimatedDays: null } }),
    ]
    queryMocks.useSnapshot.mockReturnValue({ data: snapshot(products), isLoading: false, isError: false, isFetching: false, refetch: vi.fn() })
    renderPage()
    expect(screen.getAllByText("Out of Stock").length).toBeGreaterThan(0)
    expect(screen.getAllByText("In Stock").length).toBeGreaterThan(0)
    expect(screen.getByText(/No Recorded Sales during the last 1 month/i)).toBeInTheDocument()
    expect(screen.getByText("1.25 units recorded during the selected period, but none qualify for the current estimate history.")).toBeInTheDocument()
    expect(screen.queryByText(/Slow|Poor Seller|Low Demand/i)).not.toBeInTheDocument()
  })

  it("shows a provisional days-of-stock estimate when only part of the selected history is available", () => {
    const provisional = product({
      stock: { currentQuantity: "10.000", lowStockThreshold: "2.000", state: "IN_STOCK", reorderAttention: false },
      salesObservation: { enabled: true, eligibleMonths: 2, completeWindow: false, contextCode: "RECORDED_SALES_OBSERVED", recordedSalesQuantity: "2.000", distinctSaleDates: 4, averageRecordedQuantityPerDay: "0.03333333333333333333" },
      daysOfStock: { status: "ESTIMATE_AVAILABLE", unavailableReason: null, estimatedDays: "300.000" },
      inventoryMovementObservation: { eligibleMonths: 2, completeWindow: false, contextCode: "INSUFFICIENT_HISTORY", movementCount: 3, netMovementQuantity: "-2.000" },
    })
    const selected = { ...snapshot([provisional]), salesWindowMonths: 6 }
    queryMocks.useSnapshot.mockReturnValue({ data: selected, isLoading: false, isError: false, isFetching: false, refetch: vi.fn() })
    renderPage()
    expect(screen.getByText("300.0 days")).toBeInTheDocument()
    expect(screen.getByText(/2 units recorded during the selected period\. Eligible sales history for the estimate covers 2 months of 6 months selected/i)).toBeInTheDocument()
    expect(screen.getByText(/Early estimate: 300.0 days based on 2 of 6 months of sales/i)).toBeInTheDocument()
    expect(screen.getByText(/Movement history covers 2 of 6 months; this does not prevent a sales-based estimate/i)).toBeInTheDocument()
  })

  it("shows a provisional estimate from a single recorded sale day", () => {
    const provisional = product({
      stock: { currentQuantity: "10.000", lowStockThreshold: "2.000", state: "IN_STOCK", reorderAttention: false },
      salesObservation: { enabled: true, eligibleMonths: 0, completeWindow: false, contextCode: "NO_ELIGIBLE_SALES", recordedSalesQuantity: "2.000", distinctSaleDates: 0, averageRecordedQuantityPerDay: null },
      daysOfStock: { status: "PROVISIONAL_ESTIMATE", unavailableReason: null, estimatedDays: "5.000", estimateBasis: "RECORDED_SALES_FALLBACK", basisSaleDates: 1 },
    })
    queryMocks.useSnapshot.mockReturnValue({ data: snapshot([provisional]), isLoading: false, isError: false, isFetching: false, refetch: vi.fn() })
    renderPage()
    expect(screen.getByText("5.0 days")).toBeInTheDocument()
    expect(screen.getByText("Provisional estimate")).toBeInTheDocument()
    expect(screen.getByText(/Provisional estimate: 5.0 days based on the available sales across 1 sale day/i)).toBeInTheDocument()
    expect(screen.getByText(/2 units recorded during the selected period\. Basis uses this limited activity for the provisional estimate/i)).toBeInTheDocument()
  })

  it("does not claim there were no sales when recorded sales fall outside estimate history", () => {
    const outsideEligibleHistory = product({
      stock: { currentQuantity: "10.000", lowStockThreshold: "2.000", state: "IN_STOCK", reorderAttention: false },
      salesObservation: { enabled: true, eligibleMonths: 1, completeWindow: true, contextCode: "NO_ELIGIBLE_SALES", recordedSalesQuantity: "2.000", distinctSaleDates: 0, averageRecordedQuantityPerDay: null },
      daysOfStock: { status: "DAYS_ESTIMATE_UNAVAILABLE", unavailableReason: "ZERO_RECORDED_SALES", estimatedDays: null },
    })
    queryMocks.useSnapshot.mockReturnValue({ data: snapshot([outsideEligibleHistory]), isLoading: false, isError: false, isFetching: false, refetch: vi.fn() })
    renderPage()
    expect(screen.getByText(/2 units were recorded, but none fall within the eligible estimate history/i)).toBeInTheDocument()
    expect(screen.queryByText(/No sales were recorded in the last 1 completed months/i)).not.toBeInTheDocument()
  })

  it("shows a provisional estimate before the three-sale-day reliability threshold", () => {
    const fewerDays = product({
      stock: { currentQuantity: "4.500", lowStockThreshold: "5.000", state: "LOW_STOCK", reorderAttention: true },
      salesObservation: { enabled: true, eligibleMonths: 1, completeWindow: true, contextCode: "RECORDED_SALES_OBSERVED", recordedSalesQuantity: "12.000", distinctSaleDates: 1, averageRecordedQuantityPerDay: "12.000" },
      daysOfStock: { status: "PROVISIONAL_ESTIMATE", unavailableReason: null, estimatedDays: "0.375", estimateBasis: "ELIGIBLE_HISTORY", basisSaleDates: 1 },
    })
    queryMocks.useSnapshot.mockReturnValue({ data: snapshot([fewerDays]), isLoading: false, isError: false, isFetching: false, refetch: vi.fn() })
    renderPage()
    expect(screen.getByText("0.4 days")).toBeInTheDocument()
    expect(screen.getByText("Provisional estimate")).toBeInTheDocument()
    expect(screen.getByText(/based on the available sales across 1 sale day/i)).toBeInTheDocument()
  })

  it("explains incomplete history and products with no recent sales", () => {
    const products = [
      product({
        productId: "product-incomplete",
        productName: "New Product",
        salesObservation: { enabled: true, eligibleMonths: 0, completeWindow: false, contextCode: "NO_ELIGIBLE_SALES", recordedSalesQuantity: "1.000", distinctSaleDates: 0, averageRecordedQuantityPerDay: null },
        daysOfStock: { status: "DAYS_ESTIMATE_UNAVAILABLE", unavailableReason: "INSUFFICIENT_HISTORY", estimatedDays: null },
      }),
      product({
        productId: "product-no-sales",
        productName: "No Sales Product",
        salesObservation: { enabled: true, eligibleMonths: 1, completeWindow: true, contextCode: "NO_RECORDED_SALES", recordedSalesQuantity: "0.000", distinctSaleDates: 0, averageRecordedQuantityPerDay: null },
        daysOfStock: { status: "DAYS_ESTIMATE_UNAVAILABLE", unavailableReason: "ZERO_RECORDED_SALES", estimatedDays: null },
      }),
    ]
    queryMocks.useSnapshot.mockReturnValue({ data: snapshot(products), isLoading: false, isError: false, isFetching: false, refetch: vi.fn() })
    renderPage()
    expect(screen.getByText(/1 unit recorded during the selected period, but none qualify for the current estimate history/i)).toBeInTheDocument()
    expect(screen.getByText(/no sales were recorded in the last 1 month/i)).toBeInTheDocument()
  })

  it("keeps Sales-disabled businesses useful without Sales claims", () => {
    const salesDisabled = product({
      salesObservation: { enabled: false, eligibleMonths: 0, completeWindow: false, contextCode: "SALES_DISABLED", recordedSalesQuantity: null, distinctSaleDates: null, averageRecordedQuantityPerDay: null },
      daysOfStock: { status: "DAYS_ESTIMATE_UNAVAILABLE", unavailableReason: "SALES_DISABLED", estimatedDays: null },
      inventoryMovementObservation: { eligibleMonths: 1, completeWindow: true, contextCode: "NO_RECORDED_INVENTORY_MOVEMENTS", movementCount: 0, netMovementQuantity: "0.000" },
    })
    queryMocks.useSnapshot.mockReturnValue({ data: { ...snapshot([salesDisabled]), modules: { smartInsightsEnabled: true, salesEnabled: false } }, isLoading: false, isError: false, isFetching: false, refetch: vi.fn() })
    renderPage()
    expect(screen.getByText("Sales-based insights require recorded Sales history.")).toBeInTheDocument()
    expect(screen.getByText("Sales-based estimates are unavailable because Sales is disabled.")).toBeInTheDocument()
    expect(screen.queryByText(/No Recorded Sales during/i)).not.toBeInTheDocument()
    expect(screen.getByText(/No recorded inventory movements during/i)).toBeInTheDocument()
  })

  it("displays 365+ without changing the canonical estimate value", () => {
    queryMocks.useSnapshot.mockReturnValue({ data: snapshot([product({ daysOfStock: { status: "ESTIMATE_AVAILABLE", unavailableReason: null, estimatedDays: "999999999999999.999" } })]), isLoading: false, isError: false, isFetching: false, refetch: vi.fn() })
    renderPage()
    expect(screen.getAllByText("365+ days").length).toBeGreaterThan(0)
  })

  it("makes search and filters explicitly page-scoped", async () => {
    const user = userEvent.setup()
    renderPage()
    expect(screen.getByText(/Search and filters apply to this page only/i)).toBeInTheDocument()
    await user.type(screen.getByRole("searchbox", { name: "Search this page" }), "missing")
    expect(screen.getByText("No matching products on this page.")).toBeInTheDocument()
    await user.clear(screen.getByRole("searchbox", { name: "Search this page" }))
    await user.selectOptions(screen.getByRole("combobox", { name: "Filter this page" }), "out")
    expect(screen.getByText("No matching products on this page.")).toBeInTheDocument()
  })

  it("uses the RPC pagination contract for next and previous pages", async () => {
    const user = userEvent.setup()
    queryMocks.useSnapshot.mockImplementation((page: number) => ({
      data: {
        ...snapshot([product({ productId: `product-${page}`, productName: `Product page ${page}` })]),
        pagination: { page, pageSize: 2, totalItems: 4, totalPages: 2 },
      },
      isLoading: false,
      isError: false,
      isFetching: false,
      refetch: vi.fn(),
    }))

    renderPage()
    expect(screen.getByText("Product page 1")).toBeInTheDocument()
    await user.click(screen.getByRole("button", { name: "Next Smart Inventory page" }))
    expect(queryMocks.useSnapshot).toHaveBeenLastCalledWith(2, 2)
    expect(screen.getByText("Product page 2")).toBeInTheDocument()
    expect(screen.getByText("Page 2 of 2")).toBeInTheDocument()
    await user.click(screen.getByRole("button", { name: "Previous Smart Inventory page" }))
    expect(queryMocks.useSnapshot).toHaveBeenLastCalledWith(1, 2)
  })

  it("shows empty, loading, and retryable error states", async () => {
    queryMocks.useSnapshot.mockReturnValue({ data: snapshot([]), isLoading: false, isError: false, isFetching: false, refetch: vi.fn() })
    renderPage()
    expect(screen.getByText("No active products to analyze.")).toBeInTheDocument()

    queryMocks.useSnapshot.mockReturnValue({ data: undefined, isLoading: true, isError: false, isFetching: true, refetch: vi.fn() })
    renderPage()
    expect(screen.getByRole("status")).toHaveTextContent(/loading smart inventory/i)

    const refetch = vi.fn()
    queryMocks.useSnapshot.mockReturnValue({ data: undefined, isLoading: false, isError: true, isFetching: false, refetch })
    renderPage()
    expect(screen.getByRole("alert")).toHaveTextContent(/smart inventory unavailable/i)
    await userEvent.setup().click(screen.getByRole("button", { name: /try again/i }))
    expect(refetch).toHaveBeenCalledOnce()
  })
})

describe("Smart Inventory configurable sales history", () => {
  it("lets owners select 6 or 12 completed months", async () => {
    const user = userEvent.setup()
    const mutate = vi.fn()
    queryMocks.useSnapshot.mockReturnValue({ data: snapshot(), isLoading: false, isError: false, isFetching: false, refetch: vi.fn() })
    queryMocks.useUpdateSalesWindow.mockReturnValue({ mutate, isPending: false, isError: false, isSuccess: false })
    renderPage()
    await user.selectOptions(screen.getByRole("combobox", { name: "Sales history period" }), "6")
    expect(mutate).toHaveBeenCalledWith(6)
    await user.selectOptions(screen.getByRole("combobox", { name: "Sales history period" }), "12")
    expect(mutate).toHaveBeenCalledWith(12)
  })

  it("uses the selected window in the product explanation", () => {
    const selected = { ...snapshot(), salesWindowMonths: 3, window: { startDate: "2026-09-01", endDateExclusive: "2026-12-01", completedBusinessMonths: 3 } }
    const noSales = product({
      salesObservation: { enabled: true, eligibleMonths: 3, completeWindow: true, contextCode: "NO_RECORDED_SALES", recordedSalesQuantity: "0.000", distinctSaleDates: 0, averageRecordedQuantityPerDay: null },
      daysOfStock: { status: "DAYS_ESTIMATE_UNAVAILABLE", unavailableReason: "ZERO_RECORDED_SALES", estimatedDays: null },
    })
    queryMocks.useSnapshot.mockReturnValue({ data: { ...selected, products: [noSales] }, isLoading: false, isError: false, isFetching: false, refetch: vi.fn() })
    renderPage()
    expect(screen.getByText(/No sales were recorded in the last 3 completed months/)).toBeInTheDocument()
  })
})
