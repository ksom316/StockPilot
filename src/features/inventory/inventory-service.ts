import type { Category, CategoryInput, InventoryBatch, InventoryMovement, InventoryWriteOff, InventoryWriteOffInput, InventoryWriteOffReason, InventoryGiveaway, InventoryGiveawayInput, Product, ProductInput, StockMovementInput } from "@/features/inventory/inventory-types"
import { fetchBusinessActorLabels } from "@/features/business/business-actors"
import { supabase } from "@/lib/supabase"

export class InventoryDataError extends Error {
  constructor(message: string, public readonly code?: string) {
    super(message)
  }
}

function requireClient() {
  if (!supabase) throw new InventoryDataError("Inventory is not configured.")
  return supabase
}

export async function fetchCategories(businessId: string): Promise<Category[]> {
  const { data, error } = await requireClient()
    .from("categories")
    .select("id, name, description")
    .eq("business_id", businessId)
    .order("name")

  if (error) throw new InventoryDataError("We couldn't load categories.", error.code)
  return data ?? []
}

export async function fetchProducts(businessId: string): Promise<Product[]> {
  const { data, error } = await requireClient()
    .from("products")
    .select("id, business_id, category_id, name, sku, description, cost_price_text:cost_price::text, selling_price_text:selling_price::text, base_unit, purchase_unit, purchase_conversion_quantity_text:purchase_conversion_quantity::text, current_quantity_text:current_quantity::text, low_stock_threshold_text:low_stock_threshold::text, is_active, batch_tracked, categories(name), product_discounts(id,title,discount_type,discount_value_text:discount_value::text,starts_at,ends_at,is_active), product_selling_units(id, unit, conversion_quantity_text:conversion_quantity::text, selling_price_text:selling_price::text)")
    .eq("business_id", businessId)
    .order("name")

  if (error) throw new InventoryDataError("We couldn't load products.", error.code)
  return (data ?? []).map((row) => {
    const category = row.categories as unknown as { name: string } | null
    return {
      id: row.id,
      businessId: row.business_id,
      categoryId: row.category_id,
      categoryName: category?.name ?? null,
      name: row.name,
      sku: row.sku,
      description: row.description,
      costPrice: row.cost_price_text,
      sellingPrice: row.selling_price_text,
      baseUnit: row.base_unit,
      purchaseUnit: row.purchase_unit,
      purchaseConversionQuantity: row.purchase_conversion_quantity_text,
      currentQuantity: row.current_quantity_text,
      lowStockThreshold: row.low_stock_threshold_text,
      isActive: row.is_active,
      batchTracked: Boolean(row.batch_tracked),
      discount: (() => { const embedded = row.product_discounts as unknown as { id: string; title: string; discount_type: "percentage" | "fixed"; discount_value_text: string; starts_at: string; ends_at: string | null; is_active: boolean } | { id: string; title: string; discount_type: "percentage" | "fixed"; discount_value_text: string; starts_at: string; ends_at: string | null; is_active: boolean }[] | null; const discount = Array.isArray(embedded) ? embedded[0] : embedded; return discount ? { id: discount.id, title: discount.title, discountType: discount.discount_type, discountValue: discount.discount_value_text, startsAt: discount.starts_at, endsAt: discount.ends_at, isActive: discount.is_active } : null })(),
      sellingUnits: (row.product_selling_units ?? []).map((unit) => ({ id: unit.id, unit: unit.unit, conversionQuantity: unit.conversion_quantity_text, sellingPrice: unit.selling_price_text })),
    }
  })
}

export async function fetchInventoryBatches(businessId: string, productId: string): Promise<InventoryBatch[]> {
  const { data, error } = await requireClient().rpc("get_product_inventory_batches", {
    p_business_id: businessId,
    p_product_id: productId,
  })
  if (error) throw new InventoryDataError("We couldn't load stock batches.", error.code)
  return (data ?? []).map((row: {
    batch_id: string; label: string; source_type: string; received_at: string;
    initial_quantity: string | number; remaining_quantity: string | number;
    unit_cost: string | number | null; cost_known: boolean
  }) => ({
    batchId: row.batch_id,
    label: row.label,
    sourceType: row.source_type,
    receivedAt: row.received_at,
    initialQuantity: String(row.initial_quantity),
    remainingQuantity: String(row.remaining_quantity),
    unitCost: row.unit_cost === null ? null : String(row.unit_cost),
    costKnown: row.cost_known,
  }))
}


export async function fetchInventoryBatchCatalog(businessId: string, productIds: string[]): Promise<Record<string, InventoryBatch[]>> {
  const entries = await Promise.all(productIds.map(async (productId) => [productId, await fetchInventoryBatches(businessId, productId)] as const))
  return Object.fromEntries(entries)
}

export async function fetchInventoryMovements(businessId: string): Promise<InventoryMovement[]> {
  const { data, error } = await requireClient()
    .from("inventory_movements")
    .select("id, business_id, product_id, movement_type, quantity_text:quantity::text, quantity_before_text:quantity_before::text, quantity_after_text:quantity_after::text, reason, actor_user_id, source_type, source_reference, created_at, products(name, sku, base_unit)")
    .eq("business_id", businessId)
    .order("created_at", { ascending: false })

  if (error) throw new InventoryDataError("We couldn't load movement history.", error.code)
  const rows = data ?? []
  const actorLabels = await fetchBusinessActorLabels(businessId, rows.map((row) => row.actor_user_id))
  return rows.map((row) => {
    const product = row.products as unknown as { name: string; sku: string | null; base_unit: string } | null
    return {
      id: row.id,
      businessId: row.business_id,
      productId: row.product_id,
      productName: product?.name ?? "Unknown product",
      productSku: product?.sku ?? "",
      baseUnit: product?.base_unit ?? "unit",
      movementType: row.movement_type,
      quantity: row.quantity_text,
      quantityBefore: row.quantity_before_text,
      quantityAfter: row.quantity_after_text,
      reason: row.reason as InventoryWriteOffReason,
      actorUserId: row.actor_user_id,
      actorLabel: row.actor_user_id ? actorLabels.get(row.actor_user_id) ?? "Unknown member · Former member" : null,
      sourceType: row.source_type,
      sourceReference: row.source_reference,
      createdAt: row.created_at,
    }
  })
}

export async function createProduct(businessId: string, input: ProductInput): Promise<string> {
  const { data, error } = await requireClient().from("products").insert({
    business_id: businessId,
    category_id: input.categoryId,
    name: input.name,
    sku: input.sku,
    description: input.description,
    cost_price: input.costPrice,
    selling_price: input.sellingPrice,
    base_unit: input.baseUnit,
    purchase_unit: input.purchaseUnit,
    purchase_conversion_quantity: input.purchaseConversionQuantity,
    low_stock_threshold: input.lowStockThreshold,
    is_active: input.isActive,
    batch_tracked: input.batchTracked,
  }).select("id").single()

  if (error) throw new InventoryDataError("We couldn't create this product.", error.code)
  await saveSellingUnits(data.id, input.sellingUnits ?? [])
  return data.id
}

export async function updateProduct(productId: string, input: ProductInput): Promise<void> {
  const updates = {
    category_id: input.categoryId,
    name: input.name,
    sku: input.sku,
    description: input.description,
    ...(!input.batchTracked ? { cost_price: input.costPrice } : {}),
    selling_price: input.sellingPrice,
    base_unit: input.baseUnit,
    purchase_unit: input.purchaseUnit,
    purchase_conversion_quantity: input.purchaseConversionQuantity,
    low_stock_threshold: input.lowStockThreshold,
    is_active: input.isActive,
    batch_tracked: input.batchTracked ?? false,
  }
  const { error } = await requireClient().from("products").update(updates).eq("id", productId)

  if (error) throw new InventoryDataError("We couldn't update this product.", error.code)
  await saveSellingUnits(productId, input.sellingUnits ?? [])
}

async function saveSellingUnits(productId: string, units: NonNullable<ProductInput["sellingUnits"]>) {
  const { error } = await requireClient().rpc("save_product_selling_units", {
    p_product_id: productId,
    p_units: units.map((unit) => ({ unit: unit.unit, conversion_quantity: unit.conversionQuantity, selling_price: unit.sellingPrice })),
  })
  if (error) throw new InventoryDataError("We couldn't save the additional selling units.", error.code)
}

export async function createCategory(businessId: string, input: CategoryInput): Promise<Category> {
  const { data, error } = await requireClient().from("categories").insert({
    business_id: businessId,
    name: input.name,
    description: null,
  }).select("id, name, description").single()

  if (error) throw new InventoryDataError("We couldn't create this category.", error.code)
  return data
}

export async function updateCategory(categoryId: string, input: CategoryInput): Promise<void> {
  const { error } = await requireClient().from("categories").update({ name: input.name }).eq("id", categoryId)
  if (error) throw new InventoryDataError("We couldn't update this category.", error.code)
}

export async function recordStockMovement(input: StockMovementInput): Promise<void> {
  const { error } = await requireClient().rpc("record_inventory_movement", {
    p_product_id: input.productId,
    p_movement_type: input.movementType,
    p_quantity: input.quantity,
    p_reason: input.reason,
    p_source_type: "manual",
    p_source_reference: null,
  })

  if (!error) return
  if (error.code === "23514" || error.message.toLowerCase().includes("negative stock")) {
    throw new InventoryDataError("There isn't enough stock for this operation. Refresh the catalog and try again.", "INSUFFICIENT_STOCK")
  }
  if (error.code === "42501") {
    throw new InventoryDataError("This stock operation is no longer permitted. Refresh your session and try again.", error.code)
  }
  throw new InventoryDataError("We couldn't record this stock operation. Please try again.", error.code)
}


export async function recordInventoryWriteOff(input: InventoryWriteOffInput): Promise<void> {
  const { error } = await requireClient().rpc("record_inventory_write_off", {
    p_product_id: input.productId,
    p_quantity: input.quantity,
    p_reason: input.reason,
    p_notes: input.notes,
    p_batch_allocations: input.batchAllocations.map((allocation) => ({
      batch_id: allocation.batchId,
      quantity: allocation.quantity,
    })),
    p_request_id: input.requestId,
  })

  if (!error) return
  if (error.code === "23514") {
    throw new InventoryDataError("Stock changed or a selected batch no longer has enough quantity. Refresh and try again.", "INSUFFICIENT_STOCK")
  }
  if (error.code === "42501") {
    throw new InventoryDataError("You don't have permission to record this write-off.", error.code)
  }
  if (error.code === "22023") {
    throw new InventoryDataError(error.message || "Check the write-off details.", error.code)
  }
  throw new InventoryDataError("We couldn't record this write-off. Please try again.", error.code)
}

export async function fetchInventoryWriteOffs(businessId: string): Promise<InventoryWriteOff[]> {
  const { data, error } = await requireClient()
    .from("inventory_write_offs")
    .select("id, product_id, quantity_text:quantity::text, reason, notes, total_cost_text:total_cost::text, cost_known, created_at, products(name, base_unit)")
    .eq("business_id", businessId)
    .order("created_at", { ascending: false })

  if (error) throw new InventoryDataError("We couldn't load write-off history.", error.code)
  return (data ?? []).map((row) => {
    const product = row.products as unknown as { name: string; base_unit: string } | null
    return {
      id: row.id,
      productId: row.product_id,
      productName: product?.name ?? "Unknown product",
      quantity: row.quantity_text,
      baseUnit: product?.base_unit ?? "unit",
      reason: row.reason,
      notes: row.notes,
      totalCost: row.total_cost_text,
      costKnown: row.cost_known,
      createdAt: row.created_at,
    }
  })
}

export async function saveProductDiscount(productId: string, input: { title: string; discountType: "percentage" | "fixed"; discountValue: string; startsAt: string; endsAt: string | null; isActive: boolean }): Promise<void> {
  const { error } = await requireClient().rpc("save_product_discount", {
    p_product_id: productId, p_title: input.title, p_discount_type: input.discountType,
    p_discount_value: input.discountValue, p_starts_at: input.startsAt,
    p_ends_at: input.endsAt, p_is_active: input.isActive,
  })
  if (error) throw new InventoryDataError(error.code === "42501" ? "Only owners and managers can manage discounts." : error.message || "We couldn't save this discount.", error.code)
}

export async function recordInventoryGiveaway(input: InventoryGiveawayInput): Promise<void> {
  const { error } = await requireClient().rpc("record_inventory_giveaway", {
    p_product_id: input.productId, p_quantity: input.quantity, p_recipient: input.recipient,
    p_reason: input.reason, p_batch_allocations: input.batchAllocations.map((item) => ({ batch_id: item.batchId, quantity: item.quantity })),
    p_request_id: input.requestId,
  })
  if (error) throw new InventoryDataError(error.code === "42501" ? "Only owners and managers can record giveaways." : error.message || "We couldn't record this giveaway.", error.code)
}

export async function fetchInventoryGiveaways(businessId: string): Promise<InventoryGiveaway[]> {
  const { data, error } = await requireClient().from("inventory_giveaways")
    .select("id,product_id,quantity_text:quantity::text,recipient,reason,total_cost_text:total_cost::text,cost_known,created_at,products(name,base_unit)")
    .eq("business_id", businessId).order("created_at", { ascending: false })
  if (error) throw new InventoryDataError("We couldn't load giveaway history.", error.code)
  return (data ?? []).map((row) => {
    const product = row.products as unknown as { name: string; base_unit: string } | null
    return { id: row.id, productId: row.product_id, productName: product?.name ?? "Unknown product", quantity: row.quantity_text, baseUnit: product?.base_unit ?? "unit", recipient: row.recipient, reason: row.reason, totalCost: row.total_cost_text, costKnown: row.cost_known, createdAt: row.created_at }
  })
}
