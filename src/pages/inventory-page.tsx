import { ArrowUpDown, FolderCog, History, PackageOpen, Pencil, Plus, Search } from "lucide-react"
import { useMemo, useState } from "react"
import { Link, useSearchParams } from "react-router-dom"

import { PageHeader } from "@/components/layout/page-header"
import { Badge } from "@/components/ui/badge"
import { Button } from "@/components/ui/button"
import { EmptyState, ErrorState, LoadingState } from "@/components/ui/state"
import { Table, TableBody, TableContainer, TableHead, TableRow, Td, Th } from "@/components/ui/table"
import { useBusiness } from "@/features/business/business-context"
import { CategoryManagerDialog } from "@/features/inventory/category-manager-dialog"
import { formatMoney, formatQuantity, getStockState, type StockState } from "@/features/inventory/inventory-format"
import { useInventoryBatches, useInventoryCatalog, useInventoryMutations, useInventoryWriteOffs, useInventoryGiveaways } from "@/features/inventory/inventory-queries"
import type { InventoryWriteOffInput, InventoryGiveawayInput, Product, ProductInput, StockMovementInput } from "@/features/inventory/inventory-types"
import { ProductFormDialog } from "@/features/inventory/product-form-dialog"
import { StockOperationDialog } from "@/features/inventory/stock-operation-dialog"
import { StockWriteOffDialog } from "@/features/inventory/stock-write-off-dialog"
import { ProductDiscountDialog } from "@/features/inventory/product-discount-dialog"
import { InventoryGiveawayDialog } from "@/features/inventory/inventory-giveaway-dialog"
import { ProductSupplierSummary, SupplierProductManagerDialog } from "@/features/purchasing/supplier-product-manager-dialog"

function discountedPrice(price: string, discount: Product["discount"]) {
  if (!discount?.isActive || new Date(discount.startsAt).getTime() > Date.now() || (discount.endsAt && new Date(discount.endsAt).getTime() <= Date.now())) return null
  const amount = Number(price)
  const value = Number(discount.discountValue)
  return discount.discountType === "percentage" ? amount * (1 - value / 100) : Math.max(0, amount - value)
}

function StockBadge({ state }: { state: StockState }) {
  const variant = state === "Out of stock" ? "destructive" : state === "Low stock" ? "warning" : "success"
  return <Badge variant={variant}>{state}</Badge>
}

export function InventoryPage() {
  const [searchParams, setSearchParams] = useSearchParams()
  const { role } = useBusiness()
  const { business, categories, products } = useInventoryCatalog()
  const mutations = useInventoryMutations()
  const writeOffs = useInventoryWriteOffs()
  const giveaways = useInventoryGiveaways()
  const [search, setSearch] = useState("")
  const [categoryFilter, setCategoryFilter] = useState("all")
  const [statusFilter, setStatusFilter] = useState("active")
  const [sortOrder, setSortOrder] = useState("default")
  const [showProductForm, setShowProductForm] = useState(false)
  const [editingProduct, setEditingProduct] = useState<Product | null>(null)
  const [stockProduct, setStockProduct] = useState<Product | null>(null)
  const [writeOffProduct, setWriteOffProduct] = useState<Product | null>(null)
  const [discountProduct, setDiscountProduct] = useState<Product | null>(null)
  const [giveawayProduct, setGiveawayProduct] = useState<Product | null>(null)
  const [supplierProduct, setSupplierProduct] = useState<Product | null>(null)
  const [showCategories, setShowCategories] = useState(false)
  const [successMessage, setSuccessMessage] = useState("")
  const stockParam = searchParams.get("stock")
  const stockFilter = stockParam === "attention" || stockParam === "low" || stockParam === "out" ? stockParam : "all"
  const canManage = role === "owner" || role === "manager" || role === "employee"
  const canManagePromotions = role === "owner" || role === "manager"

  const filteredProducts = useMemo(() => {
    const query = search.trim().toLocaleLowerCase()
    return (products.data ?? []).filter((product) => {
      const matchesSearch = !query || product.name.toLocaleLowerCase().includes(query) || Boolean(product.sku?.toLocaleLowerCase().includes(query))
      const matchesCategory = categoryFilter === "all" || (categoryFilter === "uncategorized" ? !product.categoryId : product.categoryId === categoryFilter)
      const matchesStatus = statusFilter === "all" || (statusFilter === "active" ? product.isActive : !product.isActive)
      const stockState = getStockState(product.currentQuantity, product.lowStockThreshold)
      const matchesStock = stockFilter === "all" || (stockFilter === "attention" ? stockState !== "In stock" : stockFilter === "low" ? stockState === "Low stock" : stockState === "Out of stock")
      return matchesSearch && matchesCategory && matchesStatus && matchesStock
    })
  }, [categoryFilter, products.data, search, statusFilter, stockFilter])

  const sortedProducts = useMemo(() => {
    const sorted = [...filteredProducts]
    if (sortOrder === "discount") {
      return sorted.sort((a, b) => {
        const aPrice = discountedPrice(a.sellingPrice, a.discount)
        const bPrice = discountedPrice(b.sellingPrice, b.discount)
        const aSavings = aPrice === null ? -1 : Number(a.sellingPrice) - aPrice
        const bSavings = bPrice === null ? -1 : Number(b.sellingPrice) - bPrice
        return bSavings - aSavings
      })
    }
    return sorted
  }, [filteredProducts, sortOrder])

  const saveProduct = async (input: ProductInput) => {
    if (editingProduct) {
      await mutations.updateProduct.mutateAsync({ id: editingProduct.id, input })
      setSuccessMessage(`${input.name} was updated.`)
    } else {
      await mutations.createProduct.mutateAsync(input)
      setSuccessMessage(`${input.name} was added with zero stock.`)
    }
    setEditingProduct(null)
    setShowProductForm(false)
  }

  const recordMovement = async (input: StockMovementInput) => {
    await mutations.recordMovement.mutateAsync(input)
    setSuccessMessage(`Stock for ${stockProduct?.name ?? "the product"} was updated.`)
    setStockProduct(null)
  }

  const recordGiveaway = async (input: InventoryGiveawayInput) => {
    await mutations.recordGiveaway.mutateAsync(input)
    setSuccessMessage(`Giveaway recorded for ${giveawayProduct?.name ?? "the product"}.`)
    setGiveawayProduct(null)
  }

  const recordWriteOff = async (input: InventoryWriteOffInput) => {
    await mutations.recordWriteOff.mutateAsync(input)
    setSuccessMessage(`Stock write-off recorded for ${writeOffProduct?.name ?? "the product"}.`)
    setWriteOffProduct(null)
  }

  const isLoading = products.isLoading || categories.isLoading
  const hasError = products.isError || categories.isError

  return (
    <section className="space-y-6">
      <PageHeader
        actions={canManage ? <>
          <Button onClick={() => setShowCategories(true)} variant="outline"><FolderCog aria-hidden="true" className="mr-2 size-4" />Categories</Button>
          <Button onClick={() => setShowProductForm(true)}><Plus aria-hidden="true" className="mr-2 size-4" />Add product</Button>
        </> : undefined}
        description="Manage catalog details, categories, and day-to-day stock changes."
        eyebrow="Core inventory"
        title="Product catalog"
      />

      {successMessage && <div aria-live="polite" className="rounded-lg border border-primary/25 bg-primary/5 px-4 py-3 text-sm text-primary" role="status">{successMessage}</div>}

      <div className="flex flex-wrap items-center gap-2 rounded-lg border border-border bg-muted/30 p-2.5">
        <label className="relative block flex-1 basis-56">
          <span className="sr-only">Search products</span>
          <Search aria-hidden="true" className="absolute left-3 top-1/2 size-4 -translate-y-1/2 text-muted-foreground" />
          <input className="h-9 w-full rounded-md border border-border bg-background pl-9 pr-3 text-sm outline-none focus-visible:border-primary focus-visible:ring-2 focus-visible:ring-ring" onChange={(event) => setSearch(event.target.value)} placeholder="Search name or SKU" type="search" value={search} />
        </label>
        <label>
          <span className="sr-only">Filter by category</span>
          <select className="h-9 rounded-md border border-border bg-background px-2.5 text-sm outline-none focus-visible:border-primary focus-visible:ring-2 focus-visible:ring-ring" onChange={(event) => setCategoryFilter(event.target.value)} value={categoryFilter}>
            <option value="all">All categories</option>
            <option value="uncategorized">Uncategorized</option>
            {(categories.data ?? []).map((category) => <option key={category.id} value={category.id}>{category.name}</option>)}
          </select>
        </label>
        <label>
          <span className="sr-only">Filter by status</span>
          <select className="h-9 rounded-md border border-border bg-background px-2.5 text-sm outline-none focus-visible:border-primary focus-visible:ring-2 focus-visible:ring-ring" onChange={(event) => setStatusFilter(event.target.value)} value={statusFilter}>
            <option value="active">Active products</option>
            <option value="inactive">Inactive products</option>
            <option value="all">All statuses</option>
          </select>
        </label>
        <label>
          <span className="sr-only">Sort products</span>
          <select className="h-9 rounded-md border border-border bg-background px-2.5 text-sm outline-none focus-visible:border-primary focus-visible:ring-2 focus-visible:ring-ring" onChange={(event) => setSortOrder(event.target.value)} value={sortOrder}>
            <option value="default">Default order</option>
            <option value="discount">Discount</option>
          </select>
        </label>
        <label>
          <span className="sr-only">Filter by stock attention</span>
          <select className="h-9 rounded-md border border-border bg-background px-2.5 text-sm outline-none focus-visible:border-primary focus-visible:ring-2 focus-visible:ring-ring" onChange={(event) => { const next = new URLSearchParams(searchParams); if (event.target.value === "all") next.delete("stock"); else next.set("stock", event.target.value); setSearchParams(next, { replace: true }) }} value={stockFilter}>
            <option value="all">All stock levels</option>
            <option value="attention">Needs attention</option>
            <option value="low">Low stock</option>
            <option value="out">Out of stock</option>
          </select>
        </label>
      </div>

      {isLoading && <LoadingState className="flex min-h-56 items-center justify-center rounded-lg border border-border bg-card" label="Loading products…" />}
      {hasError && !isLoading && (
        <ErrorState onRetry={() => { void products.refetch(); void categories.refetch() }} title="Inventory unavailable">We couldn't load the catalog. Please try again.</ErrorState>
      )}
      {!isLoading && !hasError && filteredProducts.length === 0 && (
        <EmptyState
          action={canManage && (products.data ?? []).length === 0 ? <Button onClick={() => setShowProductForm(true)}><Plus className="mr-2 size-4" />Add product</Button> : undefined}
          description={(products.data ?? []).length === 0 ? (canManage ? "Add your first catalog product. It will start with zero stock." : "This business has not added any products yet.") : "Adjust your search or filters to see more products."}
          icon={PackageOpen}
          title={(products.data ?? []).length === 0 ? "No products yet" : "No matching products"}
        />
      )}
      {!isLoading && !hasError && filteredProducts.length > 0 && business && (
        <>
          <TableContainer className="hidden 2xl:block overflow-x-hidden">
            <Table className="w-full min-w-0 table-fixed">
              <TableHead><tr><Th className="w-[17%]">Product</Th><Th className="w-[10%]">Category</Th><Th align="right" className="w-[11%]">Price</Th><Th align="right" className="w-[10%]">Quantity</Th><Th className="w-[10%]">Stock</Th><Th className="w-[42%]"><span className="sr-only">Actions</span></Th></tr></TableHead>
              <TableBody>{sortedProducts.map((product) => <ProductRow canManage={canManage} currency={business.currency} key={product.id} onEdit={() => setEditingProduct(product)} onManageSuppliers={() => setSupplierProduct(product)} onStock={() => setStockProduct(product)} onWriteOff={() => setWriteOffProduct(product)} onDiscount={() => setDiscountProduct(product)} onGiveaway={() => setGiveawayProduct(product)} canManagePromotions={canManagePromotions} product={product} />)}</TableBody>
            </Table>
          </TableContainer>
          <div className="grid gap-3 2xl:hidden">{sortedProducts.map((product) => <ProductCard canManage={canManage} canManagePromotions={canManagePromotions} currency={business.currency} key={product.id} onEdit={() => setEditingProduct(product)} onManageSuppliers={() => setSupplierProduct(product)} onStock={() => setStockProduct(product)} onWriteOff={() => setWriteOffProduct(product)} onDiscount={() => setDiscountProduct(product)} onGiveaway={() => setGiveawayProduct(product)} product={product} />)}</div>
        </>
      )}

      {(showProductForm || editingProduct) && business && <ProductFormDialog categories={categories.data ?? []} currency={business.currency} onClose={() => { setShowProductForm(false); setEditingProduct(null) }} onCreateCategory={async (input) => mutations.createCategory.mutateAsync(input)} onSubmit={saveProduct} product={editingProduct ?? undefined} />}
      {showCategories && <CategoryManagerDialog categories={categories.data ?? []} onClose={() => setShowCategories(false)} onCreate={async (input) => { await mutations.createCategory.mutateAsync(input) }} onUpdate={(id, input) => mutations.updateCategory.mutateAsync({ id, input })} />}
      {stockProduct && <StockOperationDialog onClose={() => setStockProduct(null)} onSubmit={recordMovement} product={stockProduct} />}
      {writeOffProduct && business && <StockWriteOffDialog currency={business.currency} onClose={() => setWriteOffProduct(null)} onSubmit={recordWriteOff} product={writeOffProduct} />}
      {business && canManagePromotions && <section className="space-y-3 rounded-xl border border-border bg-card p-4 sm:p-5"><div><h2 className="font-semibold">Stock write-off history</h2><p className="mt-1 text-sm text-muted-foreground">Items discarded because they expired, spoiled, were damaged, or went missing.</p></div>{writeOffs.isLoading ? <p className="text-sm text-muted-foreground">Loading write-off history…</p> : writeOffs.isError ? <p className="text-sm text-destructive">Write-off history is unavailable.</p> : writeOffs.data?.length ? <div className="overflow-x-auto"><Table><TableHead><tr><Th>Date</Th><Th>Product</Th><Th>Reason</Th><Th align="right">Quantity</Th><Th align="right">Recorded loss</Th></tr></TableHead><TableBody>{writeOffs.data.map((item) => <TableRow key={item.id}><Td><span className="whitespace-nowrap">{new Date(item.createdAt).toLocaleString()}</span></Td><Td><span className="font-medium">{item.productName}</span>{item.notes && <p className="mt-1 max-w-xs text-xs text-muted-foreground">{item.notes}</p>}</Td><Td className="capitalize">{item.reason === "lost" ? "Lost / missing" : item.reason}</Td><Td align="right">{formatQuantity(item.quantity)} {item.baseUnit}</Td><Td align="right">{item.costKnown && item.totalCost !== null ? formatMoney(item.totalCost, business.currency) : "Cost unknown"}</Td></TableRow>)}</TableBody></Table></div> : <p className="rounded-lg bg-muted/40 p-4 text-sm text-muted-foreground">No stock write-offs have been recorded.</p>}</section>}
      {discountProduct && business && canManagePromotions && <ProductDiscountDialog currency={business.currency} onClose={() => setDiscountProduct(null)} onSubmit={async (input) => { await mutations.saveDiscount.mutateAsync({ productId: discountProduct.id, input }) }} product={discountProduct} />}
      {giveawayProduct && business && canManagePromotions && <InventoryGiveawayDialog currency={business.currency} onClose={() => setGiveawayProduct(null)} onSubmit={recordGiveaway} product={giveawayProduct} />}
      {business && canManagePromotions && <section className="space-y-3 rounded-xl border border-border bg-card p-4 sm:p-5"><div><h2 className="font-semibold">Giveaway history</h2><p className="mt-1 text-sm text-muted-foreground">Products given away are listed here. Their known stock cost is included in Finance expenses.</p></div>{giveaways.isLoading ? <p className="text-sm text-muted-foreground">Loading giveaway history…</p> : giveaways.isError ? <p className="text-sm text-destructive">Giveaway history is unavailable.</p> : giveaways.data?.length ? <div className="overflow-x-auto"><Table><TableHead><tr><Th>Date</Th><Th>Product</Th><Th>Recipient / reason</Th><Th align="right">Quantity</Th><Th align="right">Recorded cost</Th></tr></TableHead><TableBody>{giveaways.data.map(item => <TableRow key={item.id}><Td><span className="whitespace-nowrap">{new Date(item.createdAt).toLocaleString()}</span></Td><Td className="font-medium">{item.productName}</Td><Td>{item.recipient ?? "—"}{item.reason && <p className="text-xs text-muted-foreground">{item.reason}</p>}</Td><Td align="right">{formatQuantity(item.quantity)} {item.baseUnit}</Td><Td align="right">{item.costKnown && item.totalCost !== null ? formatMoney(item.totalCost,business.currency) : "Cost unknown"}</Td></TableRow>)}</TableBody></Table></div> : <p className="rounded-lg bg-muted/40 p-4 text-sm text-muted-foreground">No giveaways have been recorded.</p>}</section>}
      {supplierProduct && <SupplierProductManagerDialog onClose={() => setSupplierProduct(null)} productId={supplierProduct.id} productName={supplierProduct.name} />}
    </section>
  )
}

function BatchSummary({ product, currency }: { product: Product; currency: string }) {
  const batches = useInventoryBatches(product.batchTracked ? product.id : "")
  if (!product.batchTracked) return null
  return <div className="mt-2 rounded-md border border-border bg-muted/20 p-2 text-xs">
    <p className="font-medium">Stock batches</p>
    {batches.isLoading ? <p className="mt-1 text-muted-foreground">Loading batches…</p> : batches.isError ? <p className="mt-1 text-destructive">Batch details unavailable.</p> : batches.data?.length ? <ul className="mt-1 space-y-1">{batches.data.map((batch) => <li className="flex flex-wrap justify-between gap-2" key={batch.batchId}><span>{batch.label}</span><span className="tabular-nums">{formatQuantity(batch.remainingQuantity)} {product.baseUnit}{batch.costKnown && batch.unitCost !== null ? ` · ${formatMoney(batch.unitCost, currency)} / unit` : " · Cost unknown"}</span></li>)}</ul> : <p className="mt-1 text-muted-foreground">No available batches.</p>}
  </div>
}

function ProductRow({ product, currency, canManage, canManagePromotions, onEdit, onStock, onWriteOff, onManageSuppliers, onDiscount, onGiveaway }: { product: Product; currency: string; canManage: boolean; canManagePromotions: boolean; onEdit: () => void; onStock: () => void; onWriteOff: () => void; onManageSuppliers: () => void; onDiscount: () => void; onGiveaway: () => void }) {
  const stockState = getStockState(product.currentQuantity, product.lowStockThreshold)
  return <TableRow className={!product.isActive ? "opacity-60" : "hover:bg-muted/30"}>
    <Td><p className="font-medium">{product.name}</p><p className="mt-1 text-xs text-muted-foreground">{product.sku ? `SKU ${product.sku}` : "No SKU"}{!product.isActive && " · Inactive"}</p><BatchSummary currency={currency} product={product} /></Td>
    <Td className="text-muted-foreground">{product.categoryName ?? "Uncategorized"}</Td>
    <Td align="right">{discountedPrice(product.sellingPrice,product.discount) !== null ? <><span className="mr-1 text-xs text-muted-foreground line-through">{formatMoney(product.sellingPrice,currency)}</span><span className="font-semibold text-primary">{formatMoney(String(discountedPrice(product.sellingPrice,product.discount)),currency)}</span><p className="text-xs text-primary">{product.discount?.title}</p></> : formatMoney(product.sellingPrice, currency)}</Td>
    <Td align="right" className="font-medium">{formatQuantity(product.currentQuantity)} {product.baseUnit}</Td>
    <Td><StockBadge state={stockState} /></Td>
    <Td className="w-[42%]"><div className="flex flex-wrap items-center justify-end gap-2"><Button asChild className="shrink-0 px-2" size="sm" variant="outline"><Link aria-label={`View stock history for ${product.name}`} to={`/inventory/movements?productId=${encodeURIComponent(product.id)}`}><History aria-hidden="true" className="mr-1.5 size-3.5" />History</Link></Button>{canManagePromotions && <><Button className="shrink-0 px-2" onClick={onDiscount} size="sm" variant="outline">{product.discount ? "Discount" : "Add discount"}</Button><Button className="shrink-0 px-2" onClick={onGiveaway} size="sm" variant="outline">Giveaway</Button></>}{canManage && <><Button aria-label={`Manage suppliers for ${product.name}`} className="shrink-0 px-2" onClick={onManageSuppliers} size="sm" variant="outline">Suppliers</Button><Button aria-label={`Manage stock for ${product.name}`} className="shrink-0 px-2" onClick={onStock} size="sm" variant="outline"><ArrowUpDown className="mr-1.5 size-3.5" />Stock</Button><Button aria-label={`Write off stock for ${product.name}`} className="shrink-0 px-2" onClick={onWriteOff} size="sm" variant="outline">Write off</Button><Button aria-label={`Edit ${product.name}`} onClick={onEdit} size="sm" variant="outline"><Pencil className="size-3.5" /></Button></>}</div></Td>
  </TableRow>
}

function ProductCard({ product, currency, canManage, canManagePromotions, onEdit, onStock, onWriteOff, onManageSuppliers, onDiscount, onGiveaway }: { product: Product; currency: string; canManage: boolean; canManagePromotions: boolean; onEdit: () => void; onStock: () => void; onWriteOff: () => void; onManageSuppliers: () => void; onDiscount: () => void; onGiveaway: () => void }) {
  const stockState = getStockState(product.currentQuantity, product.lowStockThreshold)
  return <article className={`rounded-lg border border-border bg-card p-4 ${!product.isActive ? "opacity-60" : ""}`}><div className="flex items-start justify-between gap-3"><div className="min-w-0"><h2 className="truncate font-semibold">{product.name}</h2><p className="mt-1 text-xs text-muted-foreground">{product.sku ? `SKU ${product.sku}` : "No SKU"} · {product.categoryName ?? "Uncategorized"}</p></div>{canManage && <Button aria-label={`Edit ${product.name}`} className="shrink-0" onClick={onEdit} size="sm" variant="outline"><Pencil className="size-3.5" /></Button>}</div><div className="mt-4 grid grid-cols-2 gap-3 text-sm"><div><p className="text-xs text-muted-foreground">Selling price</p><p className="mt-1 font-medium">{discountedPrice(product.sellingPrice,product.discount) !== null ? <><span className="mr-1 text-xs text-muted-foreground line-through">{formatMoney(product.sellingPrice,currency)}</span><span className="text-primary">{formatMoney(String(discountedPrice(product.sellingPrice,product.discount)),currency)}</span></> : formatMoney(product.sellingPrice,currency)} / {product.baseUnit}</p></div><div><p className="text-xs text-muted-foreground">Quantity</p><p className="mt-1 font-medium">{formatQuantity(product.currentQuantity)} {product.baseUnit}</p></div></div><p className="mt-3 text-xs text-muted-foreground">Purchased as: 1 {product.purchaseUnit} = {formatQuantity(product.purchaseConversionQuantity)} {product.baseUnit}</p><BatchSummary currency={currency} product={product} /><ProductSupplierSummary onManage={onManageSuppliers} productId={product.id} /><div className="mt-4 flex items-center justify-between"><StockBadge state={stockState} />{!product.isActive && <span className="text-xs text-muted-foreground">Inactive</span>}</div><div className="mt-4 grid grid-cols-2 gap-2"><Button asChild className="w-full" variant="outline"><Link aria-label={`View stock history for ${product.name}`} to={`/inventory/movements?productId=${encodeURIComponent(product.id)}`}><History className="mr-2 size-4" />History</Link></Button>{canManagePromotions && <><Button className="w-full" onClick={onDiscount} variant="outline">{product.discount ? "Manage discount" : "Add discount"}</Button><Button className="w-full" onClick={onGiveaway} variant="outline">Record giveaway</Button></>}{canManage && <><Button className="w-full" onClick={onStock} variant="outline"><ArrowUpDown className="mr-2 size-4" />Manage stock</Button><Button className="w-full" onClick={onWriteOff} variant="outline">Write off stock</Button></>}</div></article>
}
