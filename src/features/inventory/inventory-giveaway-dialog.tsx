import { useMemo, useRef, useState, type FormEvent } from "react"

import { Button } from "@/components/ui/button"
import { DialogShell } from "@/components/ui/dialog-shell"
import { formatMoney, formatQuantity } from "@/features/inventory/inventory-format"
import { formatScaledQuantity, parseQuantity } from "@/features/inventory/inventory-decimal"
import { useInventoryBatches } from "@/features/inventory/inventory-queries"
import { InventoryDataError } from "@/features/inventory/inventory-service"
import type { InventoryGiveawayInput, Product } from "@/features/inventory/inventory-types"

interface Props { product: Product; currency: string; onClose: () => void; onSubmit: (input: InventoryGiveawayInput) => Promise<void> }

export function InventoryGiveawayDialog({product,currency,onClose,onSubmit}:Props){
 const batches=useInventoryBatches(product.batchTracked?product.id:"")
 const [quantity,setQuantity]=useState("")
 const [batchQuantities,setBatchQuantities]=useState<Record<string,string>>({})
 const [recipient,setRecipient]=useState("")
 const [reason,setReason]=useState("")
 const [error,setError]=useState("")
 const [saving,setSaving]=useState(false)
 const lock=useRef(false)
 const selected=useMemo(()=>Object.entries(batchQuantities).flatMap(([batchId,value])=>{const p=parseQuantity(value);return p&&p.scaled>0n?[{batchId,quantity:p.value,scaled:p.scaled}]:[]}),[batchQuantities])
 const total=selected.reduce((s,x)=>s+x.scaled,0n)
 const parsed=parseQuantity(quantity)
 const finalQuantity=product.batchTracked?total:parsed?.scaled??0n
 const exceeds=finalQuantity>(parseQuantity(product.currentQuantity)?.scaled??0n)
 const available=new Map((batches.data??[]).map(b=>[b.batchId,parseQuantity(b.remainingQuantity)?.scaled??0n]))
 const invalid=product.batchTracked&&Object.entries(batchQuantities).some(([id,v])=>{if(!v.trim())return false;const p=parseQuantity(v);return !p||p.scaled<=0n||p.scaled>(available.get(id)??0n)})
 const submit=async(e:FormEvent<HTMLFormElement>)=>{
  e.preventDefault();if(lock.current)return
  if(finalQuantity<=0n||exceeds){setError(exceeds?"The selected quantity is greater than available stock.":"Enter a quantity greater than zero.");return}
  if(invalid||(product.batchTracked&&!selected.length)){setError("Enter a valid quantity for each selected batch.");return}
  if(recipient.trim().length>200||reason.trim().length>1000){setError("Check the recipient and reason lengths.");return}
  lock.current=true;setSaving(true);setError("")
  try{await onSubmit({productId:product.id,quantity:product.batchTracked?formatScaledQuantity(total):parsed!.value,recipient:recipient.trim()||null,reason:reason.trim()||null,batchAllocations:selected.map(({batchId,quantity:q})=>({batchId,quantity:q})),requestId:crypto.randomUUID()})}
  catch(cause){setError(cause instanceof InventoryDataError?cause.message:cause instanceof Error?cause.message:"We couldn't record this giveaway.")}
  finally{lock.current=false;setSaving(false)}
 }
 return <DialogShell title="Record giveaway" description={product.name+" · "+formatQuantity(product.currentQuantity)+" "+product.baseUnit+" available"} onClose={onClose} wide>
  <form className="space-y-4" onSubmit={submit}>
   {product.batchTracked?<div className="space-y-3"><div><h3 className="text-sm font-medium">Choose batch quantities</h3><p className="text-xs text-muted-foreground">You can give away stock from more than one batch.</p></div>
    {batches.isLoading&&<p className="text-sm text-muted-foreground">Loading batches…</p>}
    {batches.isError&&<p className="text-sm text-destructive">Could not load batches. Close and try again.</p>}
    {(batches.data??[]).filter(b=>(parseQuantity(b.remainingQuantity)?.scaled??0n)>0n).map(b=><div className="grid gap-2 rounded-lg border border-border p-3 sm:grid-cols-[1fr_9rem] sm:items-center" key={b.batchId}><div><p className="text-sm font-medium">{b.label}</p><p className="text-xs text-muted-foreground">{formatQuantity(b.remainingQuantity)} {product.baseUnit} available{b.costKnown&&b.unitCost!==null?" · "+formatMoney(b.unitCost,currency)+" / unit":" · Cost unknown"}</p></div><label className="space-y-1 text-xs"><span>Quantity to give away</span><input aria-label={"Quantity from "+b.label} className="h-10 w-full rounded-md border border-border bg-background px-3 text-sm" disabled={saving} inputMode="decimal" onChange={e=>setBatchQuantities(s=>({...s,[b.batchId]:e.target.value}))} placeholder="0" value={batchQuantities[b.batchId]??""}/></label></div>)}
    <div className="rounded-md bg-muted p-3 text-sm">Total giveaway: <strong>{formatScaledQuantity(total)} {product.baseUnit}</strong></div>
   </div>:<label className="block space-y-1.5 text-sm"><span>Quantity ({product.baseUnit})</span><input className="h-10 w-full rounded-md border border-border bg-background px-3" inputMode="decimal" onChange={e=>setQuantity(e.target.value)} value={quantity}/><span className="text-xs text-muted-foreground">Available: {formatQuantity(product.currentQuantity)} {product.baseUnit}</span></label>}
   <label className="block space-y-1.5 text-sm"><span>Recipient (optional)</span><input className="h-10 w-full rounded-md border border-border bg-background px-3" maxLength={200} onChange={e=>setRecipient(e.target.value)} placeholder="Person, organisation or event" value={recipient}/></label>
   <label className="block space-y-1.5 text-sm"><span>Reason / campaign (optional)</span><textarea className="min-h-20 w-full rounded-md border border-border bg-background px-3 py-2" maxLength={1000} onChange={e=>setReason(e.target.value)} placeholder="Why is this stock being given away?" value={reason}/></label>
   {exceeds&&<p className="text-sm text-destructive">The selected quantity is greater than available stock.</p>}
   {error&&<p className="rounded-md bg-destructive/10 p-3 text-sm text-destructive" role="alert">{error}</p>}
   <div className="flex justify-end gap-2"><Button onClick={onClose} type="button" variant="outline">Cancel</Button><Button disabled={saving||(product.batchTracked&&(batches.isLoading||batches.isError))} type="submit">{saving?"Recording…":"Record giveaway"}</Button></div>
  </form>
 </DialogShell>
}
