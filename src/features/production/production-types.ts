export interface RecipeIngredientInput { ingredient_product_id: string; quantity_per_serving: string }
export interface RecipeIngredient { id: string; ingredientProductId: string; ingredientName: string; baseUnit: string; quantityPerServing: string; currentQuantity: string }
export interface Recipe { id: string; productId: string; productName: string; baseUnit: string; quantityMode: "exact" | "estimate" | "learned"; ingredients: RecipeIngredient[] }
export interface ProductionSuggestion { recipeId: string; recipeIngredientId: string; ingredientProductId: string; productName: string; ingredientName: string; baseUnit: string; currentQuantity: string; suggestedQuantity: string; samples: number }

export interface ProductionBatchHistory {
  id: string
  productName: string
  portionsProduced: string
  notes: string | null
  producedAt: string
  ingredients: Array<{ name: string; quantityUsed: string; baseUnit: string }>
}
