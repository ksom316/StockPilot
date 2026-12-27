import { useMemo, useRef, useState, type FormEvent } from "react"

import { Button } from "@/components/ui/button"
import { DialogShell } from "@/components/ui/dialog-shell"
import { formatMoney, formatQuantity } from "@/features/inventory/inventory-format"
import { formatScaledQuantity, parseQuantity } from "@/features/inventory/inventory-decimal"
import { useInventoryBatches } from "@/features/inventory/inventory-queries"
import { InventoryDataError } from "@/features/inventory/inventory-service"
import type { InventoryWriteOffInput, InventoryWriteOffReason, Product } from "@/features/inventory/inventory-types"

const reasons: { value: InventoryWriteOffReason; label: string }[] = [
  { value: "expired", label: "Expired" },
  { value: "spoiled", label: "Spoiled" },
  { value: "damaged", label: "Damaged" },
  { value: "lost", label: "Lost / missing" },
  { value: "other", label: "Other" },
]

interface Props {
  product: Product
  currency: string
  onClose: () => void
  onSubmit: (input: InventoryWriteOffInput) => Promise<void>
}

export function StockWriteOffDialog({ product, currency, onClose, onSubmit }: Props) {
  const batches = useInventoryBatches(product.batchTracked ? product.id : "")
  const [quantity, setQuantity] = useState("")
  const [batchQuantities, setBatchQuantities] = useState<Record<string, string>>({})
  const [reason, setReason] = useState<InventoryWriteOffReason>("spoiled")
  const [notes, setNotes] = useState("")
  const [error, setError] = useState("")
  const [submitting, setSubmitting] = useState(false)
  const submittingRef = useRef(false)

  const selected = useMemo(() => Object.entries(batchQuantities).flatMap(([batchId, value]) => {
    const parsed = parseQuantity(value)
    return parsed && parsed.scaled > 0n ? [{ batchId, quantity: parsed.value, scaled: parsed.scaled }] : []
  }), [batchQuantities])
  const batchTotal = selected.reduce((sum, item) => sum + item.scaled, 0n)
  const parsedQuantity = parseQuantity(quantity)
  const finalQuantity = product.batchTracked ? batchTotal : parsedQuantity?.scaled ?? 0n
  const finalQuantityText = product.batchTracked
    ? selected.reduce((sum, item) => sum + Number(item.quantity), 0).toString()
    : parsedQuantity?.value ?? ""
  const exceedsStock = finalQuantity > (parseQuantity(product.currentQuantity)?.scaled ?? 0n)
  const availableByBatch = new Map((batches.data ?? []).map((batch) => [batch.batchId, parseQuantity(batch.remainingQuantity)?.scaled ?? 0n]))
  const invalidBatchInput = product.batchTracked && Object.entries(batchQuantities).some(([batchId, value]) => {
    if (value.trim() === "") return false
    const parsed = parseQuantity(value)
    return !parsed || parsed.scaled <= 0n || parsed.scaled > (availableByBatch.get(batchId) ?? 0n)
  })

  const handleSubmit = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault()
    if (submittingRef.current) return
    if (finalQuantity <= 0n || exceedsStock) {
      setError(exceedsStock ? "The write-off quantity is greater than the available stock." : "Enter a quantity greater than zero.")
      return
    }
    if (invalidBatchInput || (product.batchTracked && selected.length === 0)) {
      setError("Enter a valid quantity for each selected batch.")
      return
    }
    if (notes.trim().length > 1000) {
      setError("Notes must be 1,000 characters or fewer.")
      return
    }
    submittingRef.current = true
    setSubmitting(true)
    setError("")
    const input: InventoryWriteOffInput = {
      productId: product.id,
      quantity: product.batchTracked ? formatScaledQuantity(batchTotal) : parsedQuantity!.value,
      reason,
      notes: notes.trim() || null,
      batchAllocations: selected.map(({ batchId, quantity: amount }) => ({ batchId, quantity: amount })),
      requestId: crypto.randomUUID(),
    }
    try {
      await onSubmit(input)
    } catch (cause) {
      setError(cause instanceof InventoryDataError ? cause.message : cause instanceof Error ? cause.message : "We couldn't record this write-off.")
    } finally {
      submittingRef.current = false
      setSubmitting(false)
    }
  }

  return (
    <DialogShell description={`${product.name} · ${formatQuantity(product.currentQuantity)} ${product.baseUnit} available`} onClose={onClose} title="Write off stock" wide>
      <form className="space-y-5" noValidate onSubmit={handleSubmit}>
        {product.batchTracked ? (
          <div className="space-y-3">
            <div><h3 className="text-sm font-medium">Choose the batch or batches</h3><p className="mt-1 text-xs text-muted-foreground">Enter how much to discard from each batch. You can select more than one.</p></div>
            {batches.isLoading && <p className="text-sm text-muted-foreground">Loading available batches…</p>}
            {batches.isError && <p className="text-sm text-destructive">Batch details could not be loaded. Close and try again.</p>}
            {!batches.isLoading && !batches.isError && (batches.data ?? []).filter((batch) => Number(batch.remainingQuantity) > 0).map((batch) => (
              <div className="grid gap-2 rounded-lg border border-border p-3 sm:grid-cols-[1fr_9rem] sm:items-center" key={batch.batchId}>
                <div><p className="text-sm font-medium">{batch.label}</p><p className="text-xs text-muted-foreground">{formatQuantity(batch.remainingQuantity)} {product.baseUnit} available{batch.costKnown && batch.unitCost !== null ? ` · ${formatMoney(batch.unitCost, currency)} / ${product.baseUnit}` : " · Cost unknown"}</p></div>
                <label className="space-y-1"><span className="text-xs text-muted-foreground">Quantity to discard</span><input aria-label={`Quantity from ${batch.label}`} className="h-10 w-full rounded-md border border-border bg-background px-3 text-sm" disabled={submitting} inputMode="decimal" max={batch.remainingQuantity} onChange={(event) => setBatchQuantities((current) => ({ ...current, [batch.batchId]: event.target.value }))} placeholder="0" value={batchQuantities[batch.batchId] ?? ""} /></label>
              </div>
            ))}
            <div className="rounded-md bg-muted p-3 text-sm">Total selected: <strong>{formatScaledQuantity(batchTotal)} {product.baseUnit}</strong></div>
          </div>
        ) : (
          <div className="space-y-2"><label className="text-sm font-medium" htmlFor="write-off-quantity">Quantity to discard ({product.baseUnit})</label><input autoFocus className="h-11 w-full rounded-md border border-border bg-background px-3 text-sm" id="write-off-quantity" inputMode="decimal" onChange={(event) => setQuantity(event.target.value)} placeholder="Enter quantity" value={quantity} /><p className="text-xs text-muted-foreground">Available: {formatQuantity(product.currentQuantity)} {product.baseUnit}. Up to 3 decimal places.</p></div>
        )}
        <div className="space-y-2"><label className="text-sm font-medium" htmlFor="write-off-reason">Reason</label><select className="h-11 w-full rounded-md border border-border bg-background px-3 text-sm" id="write-off-reason" onChange={(event) => setReason(event.target.value as InventoryWriteOffReason)} value={reason}>{reasons.map((item) => <option key={item.value} value={item.value}>{item.label}</option>)}</select></div>
        <div className="space-y-2"><label className="text-sm font-medium" htmlFor="write-off-notes">Notes (optional)</label><textarea className="min-h-20 w-full rounded-md border border-border bg-background px-3 py-2 text-sm" id="write-off-notes" maxLength={1000} onChange={(event) => setNotes(event.target.value)} placeholder="Add details about the discarded stock" value={notes} /></div>
        {exceedsStock && <p className="text-sm text-destructive">The selected quantity is greater than the available stock.</p>}
        {error && <p className="rounded-md border border-destructive/25 bg-destructive/8 p-3 text-sm text-destructive" role="alert">{error}</p>}
        <div className="flex justify-end gap-3"><Button disabled={submitting} onClick={onClose} type="button" variant="outline">Cancel</Button><Button disabled={submitting || (product.batchTracked && (batches.isLoading || batches.isError))} type="submit">{submitting ? "Recording…" : "Record write-off"}</Button></div>
      </form>
    </DialogShell>
  )
}
