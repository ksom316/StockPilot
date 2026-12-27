import { QueryClient, QueryClientProvider } from "@tanstack/react-query"
import { act, renderHook } from "@testing-library/react"
import type { PropsWithChildren } from "react"
import { describe, expect, it, vi } from "vitest"

const queryMocks = vi.hoisted(() => ({
  createCategory: vi.fn(), createProduct: vi.fn(), fetchCategories: vi.fn(), fetchProducts: vi.fn(), fetchInventoryMovements: vi.fn(), fetchInventoryWriteOffs: vi.fn(),
  recordStockMovement: vi.fn(), recordInventoryWriteOff: vi.fn(), updateCategory: vi.fn(), updateProduct: vi.fn(),
}))

vi.mock("@/features/inventory/inventory-service", () => queryMocks)

import { BusinessContext } from "@/features/business/business-context"
import { inventoryKeys, useInventoryMutations, useInventoryWriteOffs } from "@/features/inventory/inventory-queries"
import { smartInventoryKeys } from "@/features/smart-inventory/smart-inventory-queries"
import { createBusinessValue, testBusiness, testMembership } from "@/test/auth-test-utils"

describe("inventory query invalidation", () => {

  it("loads write-off history for the active business", async () => {
    queryMocks.fetchInventoryWriteOffs.mockResolvedValue([{ id: "w1" }])
    const queryClient = new QueryClient({ defaultOptions: { queries: { retry: false } } })
    function Wrapper({ children }: PropsWithChildren) {
      return <QueryClientProvider client={queryClient}><BusinessContext.Provider value={createBusinessValue({ business: testBusiness, membership: testMembership, role: "owner", onboardingRequired: false })}>{children}</BusinessContext.Provider></QueryClientProvider>
    }
    const { result } = renderHook(() => useInventoryWriteOffs(), { wrapper: Wrapper })
    await act(async () => { await result.current.refetch() })
    expect(queryMocks.fetchInventoryWriteOffs).toHaveBeenCalledWith(testBusiness.id)
    expect(result.current.data).toEqual([{ id: "w1" }])
  })

  it("refreshes product stock, movements, and write-off history after a write-off", async () => {
    queryMocks.recordInventoryWriteOff.mockResolvedValue(undefined)
    const queryClient = new QueryClient({ defaultOptions: { mutations: { retry: false } } })
    const invalidate = vi.spyOn(queryClient, "invalidateQueries").mockResolvedValue(undefined)
    function Wrapper({ children }: PropsWithChildren) {
      return <QueryClientProvider client={queryClient}><BusinessContext.Provider value={createBusinessValue({ business: testBusiness, membership: testMembership, role: "owner", onboardingRequired: false })}>{children}</BusinessContext.Provider></QueryClientProvider>
    }
    const { result } = renderHook(() => useInventoryMutations(), { wrapper: Wrapper })
    await act(() => result.current.recordWriteOff.mutateAsync({
      productId: "p1", quantity: "2", reason: "spoiled", notes: null, batchAllocations: [], requestId: "r1",
    }))
    expect(queryMocks.recordInventoryWriteOff).toHaveBeenCalledOnce()
    expect(invalidate).toHaveBeenCalledWith({ queryKey: inventoryKeys.products(testBusiness.id) })
    expect(invalidate).toHaveBeenCalledWith({ queryKey: inventoryKeys.movements(testBusiness.id) })
    expect(invalidate).toHaveBeenCalledWith({ queryKey: inventoryKeys.writeOffs(testBusiness.id) })
  })

  it("refreshes only category choices after category creation", async () => {
    queryMocks.createCategory.mockResolvedValue(undefined)
    const queryClient = new QueryClient({ defaultOptions: { mutations: { retry: false } } })
    const invalidate = vi.spyOn(queryClient, "invalidateQueries").mockResolvedValue(undefined)
    function Wrapper({ children }: PropsWithChildren) {
      return <QueryClientProvider client={queryClient}><BusinessContext.Provider value={createBusinessValue({ business: testBusiness, membership: testMembership, role: "owner", onboardingRequired: false })}>{children}</BusinessContext.Provider></QueryClientProvider>
    }
    const { result } = renderHook(() => useInventoryMutations(), { wrapper: Wrapper })
    await act(() => result.current.createCategory.mutateAsync({ name: "New category" }))
    expect(invalidate).toHaveBeenCalledWith({ queryKey: inventoryKeys.categories(testBusiness.id) })
    expect(invalidate).not.toHaveBeenCalledWith({ queryKey: inventoryKeys.products(testBusiness.id) })
    expect(invalidate).not.toHaveBeenCalledWith({ queryKey: inventoryKeys.movements(testBusiness.id) })
  })

  it("refreshes product quantities and history after stock movement, but not categories", async () => {
    queryMocks.recordStockMovement.mockResolvedValue(undefined)
    const queryClient = new QueryClient({ defaultOptions: { mutations: { retry: false } } })
    const invalidate = vi.spyOn(queryClient, "invalidateQueries").mockResolvedValue(undefined)
    function Wrapper({ children }: PropsWithChildren) {
      return (
        <QueryClientProvider client={queryClient}>
          <BusinessContext.Provider value={createBusinessValue({ business: testBusiness, membership: testMembership, role: "owner", onboardingRequired: false })}>
            {children}
          </BusinessContext.Provider>
        </QueryClientProvider>
      )
    }

    const { result } = renderHook(() => useInventoryMutations(), { wrapper: Wrapper })
    await act(() => result.current.recordMovement.mutateAsync({ productId: "p1", movementType: "stock_in", quantity: "2", reason: null }))

    expect(queryMocks.recordStockMovement).toHaveBeenCalledOnce()
    expect(invalidate).toHaveBeenCalledWith({ queryKey: inventoryKeys.products(testBusiness.id) })
    expect(invalidate).toHaveBeenCalledWith({ queryKey: inventoryKeys.movements(testBusiness.id) })
    expect(invalidate).toHaveBeenCalledWith({ queryKey: smartInventoryKeys.snapshots(testBusiness.id) })
    expect(invalidate).not.toHaveBeenCalledWith({ queryKey: inventoryKeys.categories(testBusiness.id) })
  })

  it("refreshes category choices and product category labels only after category edits", async () => {
    queryMocks.updateCategory.mockResolvedValue(undefined)
    const queryClient = new QueryClient({ defaultOptions: { mutations: { retry: false } } })
    const invalidate = vi.spyOn(queryClient, "invalidateQueries").mockResolvedValue(undefined)
    function Wrapper({ children }: PropsWithChildren) {
      return <QueryClientProvider client={queryClient}><BusinessContext.Provider value={createBusinessValue({ business: testBusiness, membership: testMembership, role: "owner", onboardingRequired: false })}>{children}</BusinessContext.Provider></QueryClientProvider>
    }
    const { result } = renderHook(() => useInventoryMutations(), { wrapper: Wrapper })
    await act(() => result.current.updateCategory.mutateAsync({ id: "cat-1", input: { name: "Renamed" } }))
    expect(invalidate).toHaveBeenCalledWith({ queryKey: inventoryKeys.categories(testBusiness.id) })
    expect(invalidate).toHaveBeenCalledWith({ queryKey: inventoryKeys.products(testBusiness.id) })
    expect(invalidate).not.toHaveBeenCalledWith({ queryKey: inventoryKeys.movements(testBusiness.id) })
  })
})
