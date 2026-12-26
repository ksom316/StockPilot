export interface RecipeCostLineInput {
  productId: string
  name: string
  quantityPerServing: string
  baseUnitsPerRecipeUnit: string
  costPerBaseUnit: string
}

export interface RecipeCostLine extends RecipeCostLineInput {
  baseQuantityPerServing: number
  estimatedCostPerServing: number | null
}

export interface RecipeCostSummary {
  lines: RecipeCostLine[]
  totalCostPerServing: number
  missingCostNames: string[]
  isComplete: boolean
}

export function calculateRecipeCost(items: RecipeCostLineInput[]): RecipeCostSummary {
  const lines = items.map((item) => {
    const quantity = Number(item.quantityPerServing)
    const conversion = Number(item.baseUnitsPerRecipeUnit)
    const unitCost = Number(item.costPerBaseUnit)
    const validQuantity = Number.isFinite(quantity) && quantity > 0
    const validConversion = Number.isFinite(conversion) && conversion > 0
    const validCost = Number.isFinite(unitCost) && unitCost > 0
    const baseQuantityPerServing = validQuantity && validConversion ? quantity * conversion : 0
    return {
      ...item,
      baseQuantityPerServing,
      estimatedCostPerServing: validQuantity && validConversion && validCost
        ? baseQuantityPerServing * unitCost
        : null,
    }
  })
  const missingCostNames = lines.filter((line) => line.estimatedCostPerServing === null).map((line) => line.name)
  return {
    lines,
    totalCostPerServing: lines.reduce((total, line) => total + (line.estimatedCostPerServing ?? 0), 0),
    missingCostNames,
    isComplete: lines.length > 0 && missingCostNames.length === 0,
  }
}
