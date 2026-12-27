import { useState, type FormEvent } from "react"

import { Button } from "@/components/ui/button"
import { DialogShell } from "@/components/ui/dialog-shell"
import { InventoryDataError } from "@/features/inventory/inventory-service"
import type { Product } from "@/features/inventory/inventory-types"

interface Props { product: Product; currency: string; onClose: () => void; onSubmit: (input: { title: string; discountType: "percentage" | "fixed"; discountValue: string; startsAt: string; endsAt: string | null; isActive: boolean }) => Promise<void> }

export function ProductDiscountDialog({ product, currency, onClose, onSubmit }: Props) {
  const [title,setTitle]=useState(product.discount?.title ?? "Special offer")
  const [discountType,setDiscountType]=useState<"percentage"|"fixed">(product.discount?.discountType ?? "percentage")
  const [discountValue,setDiscountValue]=useState(product.discount?.discountValue ?? "")
  const [endsAt,setEndsAt]=useState(product.discount?.endsAt && new Date(product.discount.endsAt).getTime() > Date.now() ? new Date(product.discount.endsAt).toISOString().slice(0,16) : "")
  const [isActive,setIsActive]=useState(product.discount?.isActive ?? true)
  const [error,setError]=useState("")
  const [saving,setSaving]=useState(false)
  const submit=async(event:FormEvent<HTMLFormElement>)=>{
    event.preventDefault()
    if(saving)return
    const value=Number(discountValue)
    if(!title.trim() || !Number.isFinite(value) || value<=0 || (discountType==="percentage" && value>100)){setError("Enter a valid discount name and amount. Percentage discounts must be 100% or less.");return}
    if(endsAt && new Date(endsAt).getTime()<=Date.now()){setError("The end time must be in the future.");return}
    setSaving(true);setError("")
    try{await onSubmit({title:title.trim(),discountType,discountValue,startsAt:new Date().toISOString(),endsAt:endsAt?new Date(endsAt).toISOString():null,isActive});onClose()}
    catch(cause){setError(cause instanceof InventoryDataError?cause.message:cause instanceof Error?cause.message:"We couldn't save this discount.")}
    finally{setSaving(false)}
  }
  return <DialogShell title={product.discount?"Manage discount":"Create discount"} description={product.name+" · Current price "+currency+" "+product.sellingPrice} onClose={onClose}>
    <form className="space-y-4" onSubmit={submit}>
      <label className="block space-y-1.5 text-sm"><span>Discount name</span><input className="h-10 w-full rounded-md border border-border bg-background px-3" maxLength={120} onChange={e=>setTitle(e.target.value)} value={title}/></label>
      <div className="grid grid-cols-2 gap-3">
        <label className="block space-y-1.5 text-sm"><span>Discount type</span><select className="h-10 w-full rounded-md border border-border bg-background px-3" onChange={e=>setDiscountType(e.target.value as "percentage"|"fixed")} value={discountType}><option value="percentage">Percentage</option><option value="fixed">Fixed amount</option></select></label>
        <label className="block space-y-1.5 text-sm"><span>{discountType==="percentage"?"Percent off":"Amount off ("+currency+")"}</span><input className="h-10 w-full rounded-md border border-border bg-background px-3" inputMode="decimal" onChange={e=>setDiscountValue(e.target.value)} value={discountValue}/></label>
      </div>
      <label className="block space-y-1.5 text-sm"><span>End date (optional)</span><input className="h-10 w-full rounded-md border border-border bg-background px-3" onChange={e=>setEndsAt(e.target.value)} type="datetime-local" value={endsAt}/></label>
      <label className="flex items-center gap-2 text-sm"><input checked={isActive} onChange={e=>setIsActive(e.target.checked)} type="checkbox"/>Discount is active</label>
      <p className="text-xs text-muted-foreground">The discount starts immediately. Sales staff can see the reduced price, but only owners and managers can change this offer.</p>
      {error&&<p className="rounded-md bg-destructive/10 p-3 text-sm text-destructive" role="alert">{error}</p>}
      <div className="flex justify-end gap-2"><Button onClick={onClose} type="button" variant="outline">Cancel</Button><Button disabled={saving} type="submit">{saving?"Saving…":"Save discount"}</Button></div>
    </form>
  </DialogShell>
}
