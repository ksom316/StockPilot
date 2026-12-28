import { ChevronLeft, ChevronRight, PackageSearch } from "lucide-react"
import { useEffect, useMemo, useState } from "react"

import { Button } from "@/components/ui/button"
import { Badge } from "@/components/ui/badge"
import { PageHeader } from "@/components/layout/page-header"
import { StatCard } from "@/components/ui/stat-card"
import { useBusiness } from "@/features/business/business-context"
import { formatEstimatedDays, formatSmartDateRange, formatSmartQuantity } from "@/features/smart-inventory/smart-inventory-format"
import { SMART_INVENTORY_PAGE_SIZE, useSmartInventorySnapshot, useUpdateSmartInventoryRestockDays, useUpdateSmartInventorySalesWindow } from "@/features/smart-inventory/smart-inventory-queries"
import type { SmartInventoryProduct, SmartInventoryStockState } from "@/features/smart-inventory/smart-inventory-types"

type PageFilter = "all" | "attention" | "out" | "low" | "history"

const stockLabels: Record<SmartInventoryStockState, string> = {
  OUT_OF_STOCK: "Out of Stock",
  LOW_STOCK: "Low Stock",
  IN_STOCK: "In Stock",
}

function StockState({ state }: { state: SmartInventoryStockState }) {
  const classes = state === "OUT_OF_STOCK"
    ? "border-destructive/25 bg-destructive/10 text-destructive"
    : state === "LOW_STOCK"
      ? "border-amber-300 bg-amber-50 text-amber-800"
      : "border-primary/25 bg-primary/5 text-primary"
  return <Badge className={classes} variant="outline">{stockLabels[state]}</Badge>
}

function formatMonthCount(months: number) { return `${months} ${months === 1 ? "month" : "months"}` }

function salesExplanation(product: SmartInventoryProduct, windowLabel: string, windowMonths: number) {
  const observation = product.salesObservation
  if (observation.contextCode === "SALES_DISABLED") return "Sales-based insights require recorded Sales history."
  if (observation.contextCode === "INSUFFICIENT_HISTORY") return `No eligible sales history is available yet for the selected ${formatMonthCount(windowMonths)} period.`
  if (observation.contextCode === "NO_ELIGIBLE_SALES") {
    if (product.daysOfStock.status === "PROVISIONAL_ESTIMATE" && product.daysOfStock.estimateBasis === "RECORDED_SALES_FALLBACK") {
      return `${formatSmartQuantity(observation.recordedSalesQuantity)} units recorded during the selected period. Basis uses this limited activity for the provisional estimate because there is not yet a full eligible month.`
    }
    return `${formatSmartQuantity(observation.recordedSalesQuantity)} units recorded during the selected period, but none qualify for the current estimate history.`
  }
  if (observation.contextCode === "NO_RECORDED_SALES") return `No Recorded Sales during the last ${formatMonthCount(windowMonths)} (${windowLabel}).`
  if (observation.eligibleMonths < windowMonths) return `${formatSmartQuantity(observation.recordedSalesQuantity)} units recorded during the selected period. Eligible sales history for the estimate covers ${formatMonthCount(observation.eligibleMonths)} of ${formatMonthCount(windowMonths)} selected months.`
  return `${formatSmartQuantity(observation.recordedSalesQuantity)} units recorded in Sales across ${observation.distinctSaleDates ?? 0} Sales dates during the last ${formatMonthCount(windowMonths)}.`
}

function estimateExplanation(product: SmartInventoryProduct, windowMonths: number) {
  if (product.daysOfStock.status === "PROVISIONAL_ESTIMATE") {
    const saleDays = product.daysOfStock.basisSaleDates ?? product.salesObservation.distinctSaleDates ?? 0
    return `Provisional estimate: ${formatEstimatedDays(product.daysOfStock.estimatedDays)} based on the available sales across ${saleDays} ${saleDays === 1 ? "sale day" : "sale days"}. This is an early guide, not a reliable sales pattern yet.`
  }
  if (product.daysOfStock.status === "ESTIMATE_AVAILABLE") {
    const eligibleMonths = product.salesObservation.eligibleMonths
    return eligibleMonths < windowMonths
      ? `Early estimate: ${formatEstimatedDays(product.daysOfStock.estimatedDays)} based on ${eligibleMonths} of ${windowMonths} months of sales. More history will improve reliability.`
      : `Based on Recorded Sales across the last ${windowMonths} completed months: ${formatEstimatedDays(product.daysOfStock.estimatedDays)}.`
  }
  switch (product.daysOfStock.unavailableReason) {
    case "SALES_DISABLED": return "Turn on the Sales module and record sales to get a stock-days estimate."
    case "INSUFFICIENT_HISTORY": return product.salesObservation.eligibleMonths > 0
      ? "An estimate will be available after sales are recorded on at least 3 separate days."
      : `No eligible sales history is available yet for the selected ${formatMonthCount(windowMonths)} period.`
    case "OUT_OF_STOCK": return "There is no stock left to estimate. Restock this product to see how many days your stock may last."
    case "ZERO_RECORDED_SALES": {
      const recordedSales = formatSmartQuantity(product.salesObservation.recordedSalesQuantity)
      if (product.salesObservation.recordedSalesQuantity !== null && product.salesObservation.recordedSalesQuantity !== "0" && product.salesObservation.recordedSalesQuantity !== "0.000") {
        return `${recordedSales} units were recorded, but none fall within the eligible estimate history. Record sales during the eligible history on at least 3 separate days before Basis can estimate how long this stock may last.`
      }
      return `No sales were recorded in the last ${windowMonths} completed months, so Basis cannot calculate how quickly this product is selling.`
    }
    case "FEWER_THAN_THREE_SALE_DATES": {
      const recordedDays = product.salesObservation.distinctSaleDates ?? 0
      const daysNeeded = Math.max(0, 3 - recordedDays)
      return `Sales have been recorded on ${recordedDays} of the 3 different days needed. Record sales on ${daysNeeded} more ${daysNeeded === 1 ? "day" : "days"} to unlock this estimate.`
    }
    default: return "This estimate is not available for the current facts."
  }
}

function movementExplanation(product: SmartInventoryProduct, windowMonths: number) {
  if (product.inventoryMovementObservation.contextCode === "NO_RECORDED_INVENTORY_MOVEMENTS") return `No recorded inventory movements during the last ${windowMonths} completed months.`
  if (product.inventoryMovementObservation.contextCode === "INSUFFICIENT_HISTORY") return `Movement history covers ${product.inventoryMovementObservation.eligibleMonths} of ${windowMonths} months; this does not prevent a sales-based estimate.`
  return null
}

function ProductInsight({ product, windowLabel, restockWarningDays, windowMonths }: { product: SmartInventoryProduct; windowLabel: string; restockWarningDays: number; windowMonths: number }) {
  const stockExplanation = product.stock.reorderAttention && product.stock.state === "IN_STOCK" && product.daysOfStock.status === "ESTIMATE_AVAILABLE"
    ? `Based on recorded sales, current stock is estimated to last ${formatEstimatedDays(product.daysOfStock.estimatedDays)}. This is within your ${restockWarningDays}-day restock warning window.`
    : product.stock.state === "OUT_OF_STOCK"
    ? "Current stock is zero."
    : product.stock.state === "LOW_STOCK"
      ? `Current stock is ${formatSmartQuantity(product.stock.currentQuantity)} units, at or below the stock threshold of ${formatSmartQuantity(product.stock.lowStockThreshold)}.`
      : `Current stock is ${formatSmartQuantity(product.stock.currentQuantity)} units.`
  const movement = movementExplanation(product, windowMonths)

  return (
    <article className="rounded-xl border border-border bg-card p-4 sm:p-5">
      <div className="flex flex-col gap-3 sm:flex-row sm:items-start sm:justify-between">
        <div className="min-w-0">
          <h2 className="truncate font-semibold">{product.productName}</h2>
          <p className="mt-1 text-xs text-muted-foreground">SKU {product.productSku || "Not provided"}</p>
        </div>
        <div className="flex flex-wrap items-center gap-2"><StockState state={product.stock.state} />{product.daysOfStock.status === "PROVISIONAL_ESTIMATE" && <Badge variant="outline">Provisional estimate</Badge>}{product.stock.reorderAttention && product.stock.state === "IN_STOCK" && <Badge className="border-amber-300 bg-amber-50 text-amber-800" variant="outline">Restock soon</Badge>}</div>
      </div>
      <dl className="mt-5 grid gap-4 sm:grid-cols-3">
        <div><dt className="text-xs text-muted-foreground">Current Stock</dt><dd className="mt-1 font-medium">{formatSmartQuantity(product.stock.currentQuantity)} units</dd></div>
        <div><dt className="text-xs text-muted-foreground">Recorded Sales</dt><dd className="mt-1 font-medium">{product.salesObservation.recordedSalesQuantity === null ? "Unavailable" : `${formatSmartQuantity(product.salesObservation.recordedSalesQuantity)} units`}</dd></div>
        <div><dt className="text-xs text-muted-foreground">Estimated Days of Stock</dt><dd className="mt-1 font-medium">{product.daysOfStock.status !== "DAYS_ESTIMATE_UNAVAILABLE" ? formatEstimatedDays(product.daysOfStock.estimatedDays) : "Unavailable"}</dd></div>
      </dl>
      <div className="mt-5 space-y-2 border-t border-border pt-4 text-sm text-muted-foreground">
        <p>{stockExplanation}</p>
        <p>{salesExplanation(product, windowLabel, windowMonths)}</p>
        <p>{estimateExplanation(product, windowMonths)}</p>
        {movement && <p>{movement}</p>}
      </div>
    </article>
  )
}

export function InventoryInsightsPage() {
  const { enabledModules, role } = useBusiness()
  const [page, setPage] = useState(1)
  const [search, setSearch] = useState("")
  const [filter, setFilter] = useState<PageFilter>("all")
  const [restockDays, setRestockDays] = useState("7")
  const [salesWindowMonths, setSalesWindowMonths] = useState("1")
  const restockMutation = useUpdateSmartInventoryRestockDays()
  const salesWindowMutation = useUpdateSmartInventorySalesWindow()
  const query = useSmartInventorySnapshot(page, SMART_INVENTORY_PAGE_SIZE)
  const snapshot = query.data
  // Hydrate editable controls from business-wide settings returned by the server.
  // eslint-disable-next-line react-hooks/set-state-in-effect
  useEffect(() => { if (snapshot) { setRestockDays(String(snapshot.restockWarningDays)); setSalesWindowMonths(String(snapshot.salesWindowMonths)) } }, [snapshot?.restockWarningDays, snapshot?.salesWindowMonths])

  const visibleProducts = useMemo(() => {
    const normalizedSearch = search.trim().toLocaleLowerCase()
    return (snapshot?.products ?? []).filter((product) => {
      const matchesSearch = !normalizedSearch || product.productName.toLocaleLowerCase().includes(normalizedSearch) || (product.productSku ?? "").toLocaleLowerCase().includes(normalizedSearch)
      const matchesFilter = filter === "all"
        || (filter === "attention" && product.stock.reorderAttention)
        || (filter === "out" && product.stock.state === "OUT_OF_STOCK")
        || (filter === "low" && product.stock.state === "LOW_STOCK")
        || (filter === "history" && product.salesObservation.contextCode === "INSUFFICIENT_HISTORY")
      return matchesSearch && matchesFilter
    })
  }, [filter, search, snapshot?.products])

  if (!enabledModules.includes("smart_insights") || !["owner", "manager", "employee"].includes(role ?? "")) {
    return null
  }

  const pageProducts = snapshot?.products ?? []
  const outOfStock = pageProducts.filter((product) => product.stock.state === "OUT_OF_STOCK").length
  const lowStock = pageProducts.filter((product) => product.stock.state === "LOW_STOCK").length
  const insufficient = pageProducts.filter((product) => product.salesObservation.contextCode === "INSUFFICIENT_HISTORY").length
  const windowLabel = snapshot ? formatSmartDateRange(snapshot.window.startDate, snapshot.window.endDateExclusive) : "the completed history window"
  const totalPages = snapshot?.pagination.totalPages ?? 0

  return (
    <section aria-labelledby="smart-inventory-heading" className="space-y-6">
      <PageHeader description="Use inventory and Recorded Sales history to understand stock attention and recent product activity." eyebrow="Deterministic inventory intelligence" title="Smart Inventory" titleId="smart-inventory-heading" />

      {query.isLoading && <div className="flex min-h-56 items-center justify-center rounded-xl border border-border bg-card" role="status"><span aria-hidden="true" className="mr-3 size-5 animate-spin rounded-full border-2 border-border border-t-primary" />Loading Smart Inventory…</div>}
      {query.isError && !query.isLoading && <div className="rounded-xl border border-destructive/25 bg-card p-8 text-center" role="alert"><h2 className="text-lg font-semibold">Smart Inventory unavailable</h2><p className="mt-2 text-muted-foreground">We couldn't load current inventory intelligence. Please try again.</p><Button className="mt-5" onClick={() => void query.refetch()} variant="outline">Try again</Button></div>}

      {snapshot && !query.isError && (
        <>
          <div className="rounded-xl border border-border bg-card p-4 shadow-sm">
            <div className="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
              <div><h2 className="font-semibold">Sales history period</h2><p className="mt-1 max-w-2xl text-sm text-muted-foreground">Choose how many completed calendar months Basis uses to calculate sales velocity and estimated days of stock. Longer periods can help products that sell less often.</p><p className="mt-1 text-xs text-muted-foreground">This setting applies to everyone in this business. Default: 1 month. Choose any whole period from 1 to 12 months.</p></div>
              {(role === "owner" || role === "manager") ? <label className="grid gap-1 text-sm font-medium">Sales history
                <select aria-label="Sales history period" className="h-10 min-w-40 rounded-md border border-border bg-background px-3 text-sm" disabled={salesWindowMutation.isPending} onChange={(event) => { const value = Number(event.target.value); setSalesWindowMonths(event.target.value); salesWindowMutation.mutate(value) }} value={salesWindowMonths}>
                  {Array.from({ length: 12 }, (_, index) => index + 1).map((months) => <option key={months} value={months}>{months} {months === 1 ? "month" : "months"}</option>)}
                </select>
              </label> : <p className="text-sm text-muted-foreground">Only owners and managers can change this setting.</p>}
            </div>
            {salesWindowMutation.isError && <p className="mt-3 text-sm text-destructive" role="alert">Couldn't save the sales history period. Please try again.</p>}
            {salesWindowMutation.isSuccess && <p className="mt-3 text-sm text-primary" role="status">Sales history period updated.</p>}
          </div>
          <div className="rounded-xl border border-border bg-card p-4 shadow-sm">
            <div className="flex flex-col gap-4 sm:flex-row sm:items-center sm:justify-between">
              <div>
                <h2 className="font-semibold">Restock warning</h2>
                <p className="mt-1 max-w-2xl text-sm text-muted-foreground">Basis checks recorded sales across the selected completed calendar-month window. When reliable sales history shows that current stock may last no longer than this setting, the product is flagged for restocking. Existing low-stock and out-of-stock warnings remain active.</p>
                <p className="mt-1 text-xs text-muted-foreground">Restock warning: {snapshot.restockWarningDays} days · Sales history: {snapshot.salesWindowMonths} {snapshot.salesWindowMonths === 1 ? "month" : "months"}</p>
              </div>
              {(role === "owner" || role === "manager") ? (
                <form className="flex flex-wrap items-end gap-2" onSubmit={(event) => { event.preventDefault(); const value = Number(restockDays); if (Number.isInteger(value) && value >= 1 && value <= 365) restockMutation.mutate(value) }}>
                  <label className="grid gap-1 text-sm font-medium">Warn when estimated stock reaches
                    <span className="flex items-center gap-2">
                      <input aria-label="Restock warning days" className="h-10 w-24 rounded-md border border-border bg-background px-3 text-sm" inputMode="numeric" max={365} min={1} onChange={(event) => setRestockDays(event.target.value)} type="number" value={restockDays} />
                      <span className="text-sm text-muted-foreground">days</span>
                    </span>
                  </label>
                  <Button disabled={restockMutation.isPending || !/^\d+$/.test(restockDays) || Number(restockDays) < 1 || Number(restockDays) > 365 || Number(restockDays) === snapshot.restockWarningDays} type="submit">{restockMutation.isPending ? "Saving…" : "Save setting"}</Button>
                </form>
              ) : <p className="text-sm text-muted-foreground">Only owners and managers can change this setting.</p>}
            </div>
            {restockMutation.isError && <p className="mt-3 text-sm text-destructive" role="alert">Couldn't save this setting. Please try again.</p>}
            {restockMutation.isSuccess && <p className="mt-3 text-sm text-primary" role="status">Restock warning updated.</p>}
          </div>
          <div className="rounded-xl border border-border bg-card p-4 shadow-sm">
            <div className="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
              <div><h2 className="font-semibold">Attention on this page</h2><p className="mt-1 text-sm text-muted-foreground">Counts reflect only the currently loaded page, not the full catalog.</p></div>
              <p className="text-sm text-muted-foreground">{snapshot.pagination.totalItems} active {snapshot.pagination.totalItems === 1 ? "product" : "products"} · Page {snapshot.pagination.page} of {Math.max(snapshot.pagination.totalPages, 1)}</p>
            </div>
            <div className="mt-4 grid gap-3 sm:grid-cols-3">
              <StatCard label="Out of Stock" tone="destructive" value={outOfStock} />
              <StatCard label="Low Stock" tone="warning" value={lowStock} />
              <StatCard help={`${snapshot.salesWindowMonths}-month observation window`} label="Insufficient History" value={insufficient} />
            </div>
          </div>

          <div className="grid gap-3 rounded-xl border border-border bg-card p-4 shadow-sm sm:grid-cols-[minmax(0,1fr)_14rem]">
            <label><span className="sr-only">Search this page</span><input aria-label="Search this page" className="h-10 w-full rounded-md border border-border bg-background px-3 text-sm outline-none focus-visible:border-primary focus-visible:ring-2 focus-visible:ring-primary/20" onChange={(event) => setSearch(event.target.value)} placeholder="Search this page by name or SKU" type="search" value={search} /></label>
            <label><span className="sr-only">Filter this page</span><select aria-label="Filter this page" className="h-10 w-full rounded-md border border-border bg-background px-3 text-sm outline-none focus-visible:border-primary focus-visible:ring-2 focus-visible:ring-primary/20" onChange={(event) => setFilter(event.target.value as PageFilter)} value={filter}><option value="all">All on this page</option><option value="attention">Needs attention</option><option value="out">Out of Stock</option><option value="low">Low Stock</option><option value="history">Insufficient History</option></select></label>
          </div>
          <p className="text-xs text-muted-foreground">Search and filters apply to this page only because the Smart Inventory data contract does not provide server-side search or filtering.</p>

          {visibleProducts.length === 0 && <div className="rounded-xl border border-dashed border-border bg-card p-10 text-center"><PackageSearch aria-hidden="true" className="mx-auto size-10 text-muted-foreground" /><h2 className="mt-4 text-lg font-semibold">{pageProducts.length === 0 ? "No active products to analyze." : "No matching products on this page."}</h2><p className="mx-auto mt-2 max-w-md text-sm text-muted-foreground">{pageProducts.length === 0 ? "Add active products to begin reviewing stock facts." : "Adjust the page-scoped search or filter to see another fact on this page."}</p></div>}
          {visibleProducts.length > 0 && <div className="space-y-3">{visibleProducts.map((product) => <ProductInsight key={product.productId} product={product} windowLabel={windowLabel} restockWarningDays={snapshot.restockWarningDays} windowMonths={snapshot.salesWindowMonths} />)}</div>}

          {totalPages > 1 && <nav aria-label="Smart Inventory pagination" className="flex items-center justify-between rounded-xl border border-border bg-card p-3 shadow-sm"><Button aria-label="Previous Smart Inventory page" disabled={page <= 1 || query.isFetching} onClick={() => setPage((current) => Math.max(1, current - 1))} variant="outline"><ChevronLeft aria-hidden="true" className="mr-1 size-4" />Previous</Button><span className="text-sm text-muted-foreground">Page {page} of {totalPages}</span><Button aria-label="Next Smart Inventory page" disabled={page >= totalPages || query.isFetching} onClick={() => setPage((current) => Math.min(totalPages, current + 1))} variant="outline">Next<ChevronRight aria-hidden="true" className="ml-1 size-4" /></Button></nav>}
        </>
      )}
    </section>
  )
}

