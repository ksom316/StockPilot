import { QueryClient, QueryClientProvider } from "@tanstack/react-query"
import { render, screen } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import type { PropsWithChildren } from "react"
import { describe, expect, it, vi } from "vitest"

import { BusinessContext } from "@/features/business/business-context"
import { StockWriteOffDialog } from "@/features/inventory/stock-write-off-dialog"
import type { Product } from "@/features/inventory/inventory-types"
import { createBusinessValue, testBusiness, testMembership } from "@/test/auth-test-utils"

const product = {
  id: "p1", businessId: testBusiness.id, categoryId: null, categoryName: null, name: "Finished Goods",
  sku: "FG-1", description: null, costPrice: "10", sellingPrice: "20", baseUnit: "piece",
  purchaseUnit: "piece", purchaseConversionQuantity: "1", currentQuantity: "10",
  lowStockThreshold: "1", isActive: true, batchTracked: false,
} satisfies Product

const batches = [
  { batchId: "batch-a", label: "Batch A", sourceType: "production", receivedAt: "2026-12-01", initialQuantity: "5", remainingQuantity: "5", unitCost: "10", costKnown: true },
  { batchId: "batch-b", label: "Batch B", sourceType: "purchasing", receivedAt: "2026-12-02", initialQuantity: "5", remainingQuantity: "5", unitCost: "12", costKnown: true },
]

vi.mock("@/features/inventory/inventory-queries", () => ({
  useInventoryBatches: () => ({ data: batches, isLoading: false, isError: false }),
}))

function renderDialog(item: Product, onSubmit = vi.fn().mockResolvedValue(undefined)) {
  const client = new QueryClient()
  function Wrapper({ children }: PropsWithChildren) {
    return <QueryClientProvider client={client}><BusinessContext.Provider value={createBusinessValue({
      business: testBusiness, membership: testMembership, role: "owner", onboardingRequired: false,
    })}>{children}</BusinessContext.Provider></QueryClientProvider>
  }
  render(<StockWriteOffDialog currency="GHS" onClose={vi.fn()} onSubmit={onSubmit} product={item} />, { wrapper: Wrapper })
  return onSubmit
}

describe("StockWriteOffDialog", () => {
  it("records a non-batch write-off with the selected reason and quantity", async () => {
    const user = userEvent.setup()
    const submit = renderDialog(product)
    await user.type(screen.getByLabelText(/quantity to discard/i), "2.5")
    await user.selectOptions(screen.getByLabelText(/reason/i), "expired")
    await user.click(screen.getByRole("button", { name: /record write-off/i }))
    expect(submit).toHaveBeenCalledWith(expect.objectContaining({
      productId: "p1", quantity: "2.5", reason: "expired", batchAllocations: [],
    }))
  })

  it("adds quantities across multiple selected batches and submits each allocation", async () => {
    const user = userEvent.setup()
    const submit = renderDialog({ ...product, batchTracked: true })
    await user.type(screen.getByLabelText("Quantity from Batch A"), "2")
    await user.type(screen.getByLabelText("Quantity from Batch B"), "3.5")
    expect(screen.getByText(/total selected:/i)).toHaveTextContent("5.5 piece")
    await user.click(screen.getByRole("button", { name: /record write-off/i }))
    expect(submit).toHaveBeenCalledWith(expect.objectContaining({
      quantity: "5.5",
      batchAllocations: [
        { batchId: "batch-a", quantity: "2" },
        { batchId: "batch-b", quantity: "3.5" },
      ],
    }))
  })

  it("blocks a batch quantity above that batch's available balance", async () => {
    const user = userEvent.setup()
    const submit = renderDialog({ ...product, batchTracked: true })
    await user.type(screen.getByLabelText("Quantity from Batch A"), "6")
    await user.click(screen.getByRole("button", { name: /record write-off/i }))
    expect(await screen.findByRole("alert")).toHaveTextContent(/valid quantity/i)
    expect(submit).not.toHaveBeenCalled()
  })
})
