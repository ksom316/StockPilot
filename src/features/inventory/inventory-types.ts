export interface Category {
  id: string
  name: string
  description: string | null
}

export interface InventoryBatch {
  batchId: string
  label: string
  sourceType: string
  receivedAt: string
  initialQuantity: string
  remainingQuantity: string
  unitCost: string | null
  costKnown: boolean
}

export interface ProductDiscount { id: string; title: string; discountType: 'percentage' | 'fixed'; discountValue: string; startsAt: string; endsAt: string | null; isActive: boolean }

export interface Product {
  id: string
  businessId: string
  categoryId: string | null
  categoryName: string | null
  name: string
  sku: string | null
  description: string | null
  costPrice: string
  sellingPrice: string
  baseUnit: string
  purchaseUnit: string
  purchaseConversionQuantity: string
  currentQuantity: string
  lowStockThreshold: string
  isActive: boolean
  batchTracked?: boolean
  sellingUnits?: SellingUnit[]
  discount?: ProductDiscount | null
}

export interface SellingUnit {
  id?: string
  unit: string
  conversionQuantity: string
  sellingPrice: string
}

export interface SellingUnitInput {
  unit: string
  conversionQuantity: string
  sellingPrice: string
}

export interface ProductInput {
  name: string
  sku: string | null
  categoryId: string | null
  description: string | null
  costPrice: string
  sellingPrice: string
  baseUnit: string
  purchaseUnit: string
  purchaseConversionQuantity: string
  lowStockThreshold: string
  isActive: boolean
  batchTracked?: boolean
  sellingUnits?: SellingUnitInput[]
}

export interface CategoryInput {
  name: string
}

export type InventoryMovementType = "stock_in" | "stock_out" | "adjustment" | "damaged" | "lost"

export interface StockMovementInput {
  productId: string
  movementType: InventoryMovementType
  quantity: string
  reason: string | null
}

export interface InventoryMovement {
  id: string
  businessId: string
  productId: string
  productName: string
  productSku: string
  baseUnit: string
  movementType: InventoryMovementType
  quantity: string
  quantityBefore: string
  quantityAfter: string
  reason: string | null
  actorUserId: string | null
  actorLabel: string | null
  sourceType: string
  sourceReference: string | null
  createdAt: string
}


export type InventoryWriteOffReason = "expired" | "spoiled" | "damaged" | "lost" | "other"

export interface InventoryWriteOffAllocationInput {
  batchId: string
  quantity: string
}

export interface InventoryWriteOffInput {
  productId: string
  quantity: string
  reason: InventoryWriteOffReason
  notes: string | null
  batchAllocations: InventoryWriteOffAllocationInput[]
  requestId: string
}


export interface InventoryWriteOff {
  id: string
  productId: string
  productName: string
  quantity: string
  baseUnit: string
  reason: InventoryWriteOffReason
  notes: string | null
  totalCost: string | null
  costKnown: boolean
  createdAt: string
}

export interface InventoryGiveawayAllocationInput { batchId: string; quantity: string }
export interface InventoryGiveawayInput { productId: string; quantity: string; recipient: string | null; reason: string | null; batchAllocations: InventoryGiveawayAllocationInput[]; requestId: string }
export interface InventoryGiveaway { id: string; productId: string; productName: string; quantity: string; baseUnit: string; recipient: string | null; reason: string | null; totalCost: string | null; costKnown: boolean; createdAt: string }
