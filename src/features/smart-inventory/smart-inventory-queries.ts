import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query"

import { useBusiness } from "@/features/business/business-context"
import { fetchSmartInventorySnapshot, updateSmartInventoryRestockDays, updateSmartInventorySalesWindow } from "@/features/smart-inventory/smart-inventory-service"

export const SMART_INVENTORY_PAGE_SIZE = 10

export const smartInventoryKeys = {
  snapshots: (businessId: string) => ["smart-inventory", businessId] as const,
  snapshot: (businessId: string, page: number, pageSize: number) => ["smart-inventory", businessId, "snapshot", page, pageSize] as const,
}

function smartInventoryRole(role: string | null) {
  return role === "owner" || role === "manager" || role === "employee"
}

export function useSmartInventorySnapshot(page: number, pageSize = SMART_INVENTORY_PAGE_SIZE) {
  const { business, enabledModules, role } = useBusiness()
  const businessId = business?.id ?? ""
  const enabled = Boolean(businessId && enabledModules.includes("smart_insights") && smartInventoryRole(role))
  return useQuery({
    queryKey: smartInventoryKeys.snapshot(businessId, page, pageSize),
    queryFn: () => fetchSmartInventorySnapshot(businessId, page, pageSize),
    enabled,
  })
}

export function useUpdateSmartInventoryRestockDays() {
  const { business, role } = useBusiness()
  const queryClient = useQueryClient()
  const businessId = business?.id ?? ""
  return useMutation({
    mutationFn: (days: number) => {
      if (!businessId || (role !== "owner" && role !== "manager")) throw new Error("Only owners and managers can change this setting.")
      return updateSmartInventoryRestockDays(businessId, days)
    },
    onSuccess: () => queryClient.invalidateQueries({ queryKey: smartInventoryKeys.snapshots(businessId) }),
  })
}

export function useInvalidateSmartInventory() {
  const queryClient = useQueryClient()
  return (businessId: string) => queryClient.invalidateQueries({ queryKey: smartInventoryKeys.snapshots(businessId) })
}

export function useUpdateSmartInventorySalesWindow() {
  const { business, role } = useBusiness()
  const queryClient = useQueryClient()
  const businessId = business?.id ?? ""
  return useMutation({
    mutationFn: (days: 30 | 60 | 90) => {
      if (!businessId || (role !== "owner" && role !== "manager")) throw new Error("Only owners and managers can change this setting.")
      return updateSmartInventorySalesWindow(businessId, days)
    },
    onSuccess: () => queryClient.invalidateQueries({ queryKey: smartInventoryKeys.snapshots(businessId) }),
  })
}
