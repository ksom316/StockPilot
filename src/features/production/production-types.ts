export interface RecipeIngredientInput { ingredient_product_id: string; quantity_per_serving: string }
export interface RecipeMeasurementInput { ingredient_product_id: string; recipe_unit: string; base_units_per_recipe_unit: string; conversion_accuracy: "exact" | "estimated" }
export interface RecipeIngredient { id: string; ingredientProductId: string; ingredientName: string; baseUnit: string; costPerBaseUnit: string; recipeUnit: string; baseUnitsPerRecipeUnit: string; conversionAccuracy: "exact" | "estimated"; quantityPerServing: string; currentQuantity: string }
export interface Recipe { id: string; productId: string; productName: string; baseUnit: string; quantityMode: "exact" | "estimate" | "learned"; ingredients: RecipeIngredient[] }
export interface ProductionBatchCost { batchId: string; ingredientCost: string | null; productionExpenses: string; totalCost: string | null; costPerGoodUnit: string | null; costsComplete: boolean }
export interface ProductionSuggestion { recipeId: string; recipeIngredientId: string; ingredientProductId: string; productName: string; ingredientName: string; baseUnit: string; currentQuantity: string; suggestedQuantity: string; samples: number }
export interface ProductionBatchHistory { id: string; productName: string; portionsProduced: string; totalPortionsProduced: string; expectedPortions: string | null; wastedPortions: string; notes: string | null; producedAt: string; recipeSnapshotAvailable: boolean; ingredients: Array<{ name: string; quantityUsed: string; baseUnit: string; expectedQuantity: string | null; variance: string | null; measuredQuantity?: string | null; measurementUnit?: string | null; measurementAccuracy?: "exact" | "estimated" }> }

export type ProductionHistorySort = "newest" | "oldest" | "most-made" | "least-made"
