import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query"

import { useBusiness } from "@/features/business/business-context"
import {
  createCategory,
  createProduct,
  fetchCategories,
  fetchInventoryBatches,
  fetchInventoryBatchCatalog,
  fetchInventoryMovements,
  fetchInventoryWriteOffs,
  fetchInventoryGiveaways,
  recordInventoryGiveaway,
  saveProductDiscount,
  fetchProducts,
  recordStockMovement,
  recordInventoryWriteOff,
  updateCategory,
  updateProduct,
} from "@/features/inventory/inventory-service"
import type { CategoryInput, InventoryWriteOffInput, InventoryGiveawayInput, ProductInput, StockMovementInput } from "@/features/inventory/inventory-types"
import { analyticsKeys } from "@/features/analytics/analytics-queries"
import { smartInventoryKeys } from "@/features/smart-inventory/smart-inventory-queries"

export const inventoryKeys = {
  categories: (businessId: string) => ["inventory", businessId, "categories"] as const,
  products: (businessId: string) => ["inventory", businessId, "products"] as const,
  movements: (businessId: string) => ["inventory", businessId, "movements"] as const,
  batches: (businessId: string, productId: string) => ["inventory", businessId, "batches", productId] as const,
  writeOffs: (businessId: string) => ["inventory", businessId, "write-offs"] as const,
  giveaways: (businessId: string) => ["inventory", businessId, "giveaways"] as const,
}

export function useInventoryGiveaways() {
  const { business } = useBusiness()
  const businessId = business?.id ?? ""
  return useQuery({ queryKey: inventoryKeys.giveaways(businessId), queryFn: () => fetchInventoryGiveaways(businessId), enabled: Boolean(businessId) })
}

export function useInventoryWriteOffs() {
  const { business } = useBusiness()
  const businessId = business?.id ?? ""
  return useQuery({
    queryKey: inventoryKeys.writeOffs(businessId),
    queryFn: () => fetchInventoryWriteOffs(businessId),
    enabled: Boolean(businessId),
  })
}

export function useInventoryMovements() {
  const { business } = useBusiness()
  const businessId = business?.id ?? ""
  return useQuery({
    queryKey: inventoryKeys.movements(businessId),
    queryFn: () => fetchInventoryMovements(businessId),
    enabled: Boolean(businessId),
  })
}

export function useInventoryBatches(productId: string) {
  const { business } = useBusiness()
  const businessId = business?.id ?? ""
  return useQuery({
    queryKey: inventoryKeys.batches(businessId, productId),
    queryFn: () => fetchInventoryBatches(businessId, productId),
    enabled: Boolean(businessId && productId),
  })
}


export function useInventoryBatchCatalog(productIds: string[]) {
  const { business } = useBusiness()
  const businessId = business?.id ?? ""
  const ids = [...new Set(productIds)].sort()
  return useQuery({
    queryKey: ["inventory", businessId, "batch-catalog", ids],
    queryFn: () => fetchInventoryBatchCatalog(businessId, ids),
    enabled: Boolean(businessId && ids.length),
  })
}

export function useInventoryProducts() {
  const { business } = useBusiness()
  const businessId = business?.id ?? ""
  const products = useQuery({
    queryKey: inventoryKeys.products(businessId),
    queryFn: () => fetchProducts(businessId),
    enabled: Boolean(businessId),
  })
  return products
}

export function useInventoryCatalog() {
  const { business } = useBusiness()
  const categories = useQuery({
    queryKey: inventoryKeys.categories(business?.id ?? ""),
    queryFn: () => fetchCategories(business?.id ?? ""),
    enabled: Boolean(business?.id),
  })
  const products = useInventoryProducts()

  return { business, categories, products }
}

export function useInventoryMutations() {
  const { business } = useBusiness()
  const businessId = business?.id ?? ""
  const queryClient = useQueryClient()
  const invalidateProducts = () => Promise.all([
    queryClient.invalidateQueries({ queryKey: ["inventory", businessId, "batches"] }),
    queryClient.invalidateQueries({ queryKey: ["inventory", businessId, "batch-catalog"] }),
    queryClient.invalidateQueries({ queryKey: inventoryKeys.products(businessId) }),
    queryClient.invalidateQueries({ queryKey: analyticsKeys.overviews(businessId) }),
    queryClient.invalidateQueries({ queryKey: smartInventoryKeys.snapshots(businessId) }),
  ])
  const invalidateCategories = () => queryClient.invalidateQueries({ queryKey: inventoryKeys.categories(businessId) })
  const invalidateCategoryName = async () => Promise.all([
    queryClient.invalidateQueries({ queryKey: inventoryKeys.categories(businessId) }),
    invalidateProducts(),
  ])

  return {
    createProduct: useMutation({ mutationFn: (input: ProductInput) => createProduct(businessId, input), onSuccess: invalidateProducts }),
    updateProduct: useMutation({ mutationFn: ({ id, input }: { id: string; input: ProductInput }) => updateProduct(id, input), onSuccess: invalidateProducts }),
    createCategory: useMutation({ mutationFn: (input: CategoryInput) => createCategory(businessId, input), onSuccess: invalidateCategories }),
    updateCategory: useMutation({ mutationFn: ({ id, input }: { id: string; input: CategoryInput }) => updateCategory(id, input), onSuccess: invalidateCategoryName }),
    saveDiscount: useMutation({ mutationFn: ({ productId, input }: { productId: string; input: Parameters<typeof saveProductDiscount>[1] }) => saveProductDiscount(productId, input), onSuccess: invalidateProducts }),
    recordGiveaway: useMutation({ mutationFn: (input: InventoryGiveawayInput) => recordInventoryGiveaway(input), onSuccess: async () => Promise.all([invalidateProducts(), queryClient.invalidateQueries({ queryKey: inventoryKeys.movements(businessId) }), queryClient.invalidateQueries({ queryKey: inventoryKeys.giveaways(businessId) }), queryClient.invalidateQueries({ queryKey: ["finance", businessId] })]) }),
    recordWriteOff: useMutation({
      mutationFn: (input: InventoryWriteOffInput) => recordInventoryWriteOff(input),
      onSuccess: async () => Promise.all([
        invalidateProducts(),
        queryClient.invalidateQueries({ queryKey: inventoryKeys.movements(businessId) }),
        queryClient.invalidateQueries({ queryKey: inventoryKeys.writeOffs(businessId) }),
        queryClient.invalidateQueries({ queryKey: analyticsKeys.overviews(businessId) }),
      ]),
    }),
    recordMovement: useMutation({
      mutationFn: (input: StockMovementInput) => recordStockMovement(input),
      onSuccess: async () => {
        await Promise.all([
          queryClient.invalidateQueries({ queryKey: inventoryKeys.products(businessId) }),
          queryClient.invalidateQueries({ queryKey: ["inventory", businessId, "batches"] }),
          queryClient.invalidateQueries({ queryKey: ["inventory", businessId, "batch-catalog"] }),
          queryClient.invalidateQueries({ queryKey: inventoryKeys.movements(businessId) }),
          queryClient.invalidateQueries({ queryKey: analyticsKeys.overviews(businessId) }),
          queryClient.invalidateQueries({ queryKey: smartInventoryKeys.snapshots(businessId) }),
        ])
      },
    }),
  }
}
