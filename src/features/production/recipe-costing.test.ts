import { describe, expect, it } from "vitest"
import { calculateRecipeCost } from "@/features/production/recipe-costing"

describe("calculateRecipeCost", () => {
  it("converts recipe quantities to inventory units before costing", () => {
    const result = calculateRecipeCost([
      { productId: "maize", name: "Maize flour", quantityPerServing: "0.5", baseUnitsPerRecipeUnit: "1", costPerBaseUnit: "20" },
      { productId: "salt", name: "Salt", quantityPerServing: "2", baseUnitsPerRecipeUnit: "0.001", costPerBaseUnit: "8" },
    ])
    expect(result.totalCostPerServing).toBeCloseTo(10.016)
    expect(result.isComplete).toBe(true)
  })

  it("uses piece-to-weight conversions for ingredient cost", () => {
    const result = calculateRecipeCost([
      { productId: "chicken", name: "Chicken", quantityPerServing: "2", baseUnitsPerRecipeUnit: "0.125", costPerBaseUnit: "40" },
    ])
    expect(result.totalCostPerServing).toBe(10)
  })

  it("marks missing or zero ingredient costs as incomplete", () => {
    const result = calculateRecipeCost([
      { productId: "dough", name: "Maize dough", quantityPerServing: "0.5", baseUnitsPerRecipeUnit: "1", costPerBaseUnit: "0" },
      { productId: "salt", name: "Salt", quantityPerServing: "1", baseUnitsPerRecipeUnit: "1", costPerBaseUnit: "" },
    ])
    expect(result.isComplete).toBe(false)
    expect(result.missingCostNames).toEqual(["Maize dough", "Salt"])
  })
})
