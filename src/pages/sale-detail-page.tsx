import { ArrowLeft } from "lucide-react"
import { Link, useParams } from "react-router-dom"

import { SalesSectionNav } from "@/components/sales/sales-section-nav"
import { Button } from "@/components/ui/button"
import { LoadingState } from "@/components/ui/state"
import { useBusiness } from "@/features/business/business-context"
import { formatQuantity } from "@/features/inventory/inventory-format"
import { formatSaleMoney } from "@/features/sales/sales-money"
import { useSaleDetail } from "@/features/sales/sales-queries"

function formatSaleDate(value: string) {
  const date = new Date(value)
  return Number.isNaN(date.getTime()) ? "Date unavailable" : new Intl.DateTimeFormat(undefined, { dateStyle: "full", timeStyle: "short" }).format(date)
}

function labelChannel(value: string) { return ({ walk_in: "Walk-in", pickup: "Pickup", delivery: "Delivery", other: "Other" } as Record<string, string>)[value] ?? "—" }
function labelPayment(value: string) { return ({ cash: "Cash", mobile_money: "Mobile Money", card: "Card", bank_transfer: "Bank Transfer" } as Record<string, string>)[value] ?? "—" }
function labelRecorder(sale: NonNullable<ReturnType<typeof useSaleDetail>["data"]>) { return sale.recordedByLabel ?? (sale.recordedByName ? `${sale.recordedByName}${sale.recordedByRole ? ` · ${sale.recordedByRole[0].toUpperCase()}${sale.recordedByRole.slice(1)}` : ""}` : "Unknown member · Former member") }

export function SaleDetailPage() {
  const { saleId = "" } = useParams()
  const { business } = useBusiness()
  const sale = useSaleDetail(saleId)

  return (
    <section className="space-y-6">
      <SalesSectionNav />
      {sale.isLoading && <LoadingState className="rounded-lg border border-border bg-card p-8 text-center" label="Loading sale details…" />}
      {sale.isError && !sale.isLoading && <Unavailable message="We couldn't load this sale. Please try again." onRetry={() => void sale.refetch()} />}
      {!sale.isLoading && !sale.isError && !sale.data && <Unavailable message="This sale is unavailable or could not be found." />}
      {!sale.isLoading && !sale.isError && sale.data && business && (
        <>
          <header className="flex flex-wrap items-end justify-between gap-4">
            <div><Button asChild className="mb-4" size="sm" variant="outline"><Link to="/sales/history"><ArrowLeft aria-hidden="true" className="mr-2 size-4" />Sales history</Link></Button><p className="text-sm font-medium text-primary">Sale details</p><h1 className="mt-1 break-all text-2xl font-semibold tracking-tight">{sale.data.saleReference}</h1><p className="mt-2 text-muted-foreground">{formatSaleDate(sale.data.soldAt)}</p></div>
            <div className="min-w-40 rounded-lg border border-border bg-card p-4"><p className="text-sm text-muted-foreground">Total</p><p className="mt-1 text-2xl font-semibold tabular-nums">{formatSaleMoney(sale.data.total, business.currency)}</p></div>
          </header>
          <dl className="grid gap-3 rounded-lg border border-border bg-card p-4 sm:grid-cols-2"><div><dt className="text-sm text-muted-foreground">Customer</dt><dd className="mt-1 font-medium">{sale.data.customerNameSnapshot ?? "—"}</dd></div><div><dt className="text-sm text-muted-foreground">Sales channel</dt><dd className="mt-1 font-medium">{labelChannel(sale.data.salesChannel ?? "walk_in")}</dd></div><div><dt className="text-sm text-muted-foreground">Payment method</dt><dd className="mt-1 font-medium">{labelPayment(sale.data.paymentMethod ?? "cash")}</dd></div><div><dt className="text-sm text-muted-foreground">Recorded by</dt><dd className="mt-1 font-medium">{labelRecorder(sale.data)}</dd></div><div><dt className="text-sm text-muted-foreground">Items</dt><dd className="mt-1 font-medium">{sale.data.items.length}</dd></div>{sale.data.notes && <div className="sm:col-span-2"><dt className="text-sm text-muted-foreground">Note</dt><dd className="mt-1 whitespace-pre-wrap break-words">{sale.data.notes}</dd></div>}</dl>
          <section aria-labelledby="sale-items-heading" className="overflow-hidden rounded-lg border border-border bg-card">
            <div className="border-b border-border px-4 py-3"><h2 className="font-semibold" id="sale-items-heading">Items sold</h2></div>
            <ul className="divide-y divide-border">{sale.data.items.map((item) => <li className="flex flex-col gap-3 p-4 sm:flex-row sm:items-center" key={item.id}><div className="min-w-0 flex-1"><p className="break-words font-medium">{item.productName}</p><p className="mt-1 text-sm text-muted-foreground">SKU {item.productSku}</p><p className="mt-1 text-sm text-muted-foreground">{formatQuantity(item.quantity)} × {formatSaleMoney(item.unitPrice, business.currency)}</p>{item.batchAllocations && item.batchAllocations.length > 0 && <div className="mt-3 rounded-md border border-border bg-muted/20 p-3"><p className="text-xs font-semibold uppercase tracking-wide text-muted-foreground">Batch costing</p><div className="mt-2 space-y-2">{item.batchAllocations.map((allocation) => <div className="flex flex-wrap items-center justify-between gap-2 text-sm" key={allocation.batchId}><div><p className="font-medium">{allocation.batchLabel}</p><p className="text-xs text-muted-foreground">{formatQuantity(allocation.quantity)} units{allocation.unitCost !== null ? ` · Cost ${formatSaleMoney(allocation.unitCost, business.currency)} / unit` : " · Cost unknown"}</p></div><div className="text-right"><p className="font-medium tabular-nums">{allocation.totalCost !== null ? formatSaleMoney(allocation.totalCost, business.currency) : "—"} cost</p><p className={allocation.profit !== null && Number(allocation.profit) < 0 ? "text-xs text-destructive" : "text-xs text-emerald-700 dark:text-emerald-300"}>{allocation.profit !== null ? `${formatSaleMoney(allocation.profit, business.currency)} profit` : "Profit unavailable"}</p></div></div>)}</div></div>}</div><p className="text-right font-semibold tabular-nums">{formatSaleMoney(item.lineTotal, business.currency)}</p></li>)}</ul>
            <div className="flex items-center justify-between border-t border-border px-4 py-3"><span className="text-sm text-muted-foreground">Subtotal / total</span><span className="font-semibold tabular-nums">{formatSaleMoney(sale.data.total, business.currency)}</span></div>
          </section>
        </>
      )}
    </section>
  )
}

function Unavailable({ message, onRetry }: { message: string; onRetry?: () => void }) {
  return <section className="rounded-lg border border-border bg-card p-8 text-center"><h1 className="text-xl font-semibold">Sale unavailable</h1><p className="mt-2 text-sm text-muted-foreground">{message}</p>{onRetry && <Button className="mt-4" onClick={onRetry} variant="outline">Try again</Button>}<div className="mt-4"><Button asChild variant="outline"><Link to="/sales/history">Back to sales history</Link></Button></div></section>
}
