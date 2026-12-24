import { supabase } from "@/lib/supabase"
import type { ProductionSuggestion, Recipe, RecipeIngredientInput } from "@/features/production/production-types"

function client() {
  if (!supabase) throw new Error("Production is not configured.")
  return supabase
}

export async function fetchRecipes(businessId: string): Promise<Recipe[]> {
  const db = client()
  const { data, error } = await db.from("recipes")
    .select("id, product_id, quantity_mode, recipe_ingredients(id, ingredient_product_id, quantity_per_serving)")
    .eq("business_id", businessId).eq("is_active", true).order("created_at", { ascending: false })
  if (error) throw new Error("We couldn't load recipes. Please try again.")
  const rows = data ?? []
  const productIds = [...new Set(rows.map((row: any) => row.product_id))]
  const { data: finishedProducts, error: finishedError } = productIds.length
    ? await db.from("products").select("id, name, base_unit").eq("business_id", businessId).in("id", productIds)
    : { data: [], error: null }
  if (finishedError) throw new Error("We couldn't load finished products for recipes.")
  const finishedMap = new Map<string, any>()
  for (const item of finishedProducts ?? []) finishedMap.set(item.id, item)
  const ingredientIds = [...new Set(rows.flatMap((row: any) => (row.recipe_ingredients ?? []).map((item: any) => item.ingredient_product_id)))]
  const { data: ingredientProducts, error: ingredientError } = ingredientIds.length
    ? await db.from("products").select("id, name, base_unit, current_quantity").eq("business_id", businessId).in("id", ingredientIds)
    : { data: [], error: null }
  if (ingredientError) throw new Error("We couldn't load recipe ingredients. Please try again.")
  const ingredientMap = new Map<string, any>()
  for (const item of ingredientProducts ?? []) ingredientMap.set(item.id, item)
  return rows.flatMap((row: any) => {
    const finished = finishedMap.get(row.product_id)
    if (!finished) return []
    return [{
    id: row.id,
    productId: row.product_id,
    productName: finished.name,
    baseUnit: finished.base_unit,
    quantityMode: row.quantity_mode,
    ingredients: (row.recipe_ingredients ?? []).flatMap((item: any) => {
      const product = ingredientMap.get(item.ingredient_product_id)
      return product ? [{ id: item.id, ingredientProductId: item.ingredient_product_id, ingredientName: product.name, baseUnit: product.base_unit, quantityPerServing: String(item.quantity_per_serving), currentQuantity: String(product.current_quantity) }] : []
    }),
    }]
  })
}

export async function saveRecipe(productId: string, mode: "exact" | "estimate", ingredients: RecipeIngredientInput[]) {
  const { error } = await client().rpc("save_recipe", { p_product_id: productId, p_quantity_mode: mode, p_ingredients: ingredients })
  if (error) throw new Error(error.message.includes("Production module disabled") ? "Enable Recipes & Ingredient Tracking in Settings first." : "We couldn't save this recipe. Check the ingredients and try again.")
}

export async function recordProduction(recipeId: string, portions: string, ingredients: Array<{ ingredient_product_id: string; quantity_used: string }>, notes: string, requestId: string) {
  const { error } = await client().rpc("record_production", { p_recipe_id: recipeId, p_portions: portions, p_ingredients: ingredients, p_notes: notes || null, p_request_id: requestId })
  if (error) throw new Error(error.message.includes("Insufficient ingredient stock") ? "There isn't enough ingredient stock for this cooking session." : "We couldn't record this cooking session. Check the quantities and try again.")
}

export async function fetchSuggestions(businessId: string): Promise<ProductionSuggestion[]> {
  const { data, error } = await client().rpc("get_recipe_estimate_suggestions", { p_business_id: businessId })
  if (error) throw new Error("We couldn't load estimate suggestions.")
  return (data ?? []).map((row: any) => ({
    recipeId: row.recipe_id, recipeIngredientId: row.recipe_ingredient_id, ingredientProductId: row.ingredient_product_id,
    productName: row.product_name, ingredientName: row.ingredient_name, baseUnit: row.base_unit,
    currentQuantity: String(row.current_quantity), suggestedQuantity: String(row.suggested_quantity), samples: row.samples,
  }))
}

export async function reviewSuggestion(id: string, accept: boolean) {
  const { error } = await client().rpc("review_recipe_estimate_suggestion", { p_recipe_ingredient_id: id, p_accept: accept })
  if (error) throw new Error("We couldn't update this estimate. Refresh and try again.")
}

export async function fetchProductionHistory(businessId: string) {
  const db = client()
  const { data, error } = await db.from("production_batches")
    .select("id, recipe_id, portions_produced, notes, produced_at")
    .eq("business_id", businessId).order("produced_at", { ascending: false }).limit(30)
  if (error) throw new Error("We couldn't load cooking history.")
  const batches = data ?? []
  const recipeIds = [...new Set(batches.map((batch: any) => batch.recipe_id))]
  const { data: recipeRows, error: recipeError } = recipeIds.length
    ? await db.from("recipes").select("id, product_id").eq("business_id", businessId).in("id", recipeIds)
    : { data: [], error: null }
  if (recipeError) throw new Error("We couldn't load cooking history.")
  const productIds = [...new Set((recipeRows ?? []).map((recipe: any) => recipe.product_id))]
  const { data: finishedRows, error: finishedError } = productIds.length
    ? await db.from("products").select("id, name").eq("business_id", businessId).in("id", productIds)
    : { data: [], error: null }
  if (finishedError) throw new Error("We couldn't load cooking history.")
  const batchIds = batches.map((batch: any) => batch.id)
  const { data: usedRows, error: usedError } = batchIds.length
    ? await db.from("production_batch_ingredients").select("batch_id, ingredient_product_id, quantity_used").eq("business_id", businessId).in("batch_id", batchIds)
    : { data: [], error: null }
  if (usedError) throw new Error("We couldn't load cooking history.")
  const ingredientIds = [...new Set((usedRows ?? []).map((item: any) => item.ingredient_product_id))]
  const { data: ingredientRows, error: ingredientError } = ingredientIds.length
    ? await db.from("products").select("id, name, base_unit").eq("business_id", businessId).in("id", ingredientIds)
    : { data: [], error: null }
  if (ingredientError) throw new Error("We couldn't load cooking history.")
  const recipeProduct = new Map<string, string>()
  for (const recipe of recipeRows ?? []) recipeProduct.set((recipe as any).id, (recipe as any).product_id)
  const productNames = new Map<string, string>()
  for (const product of finishedRows ?? []) productNames.set((product as any).id, (product as any).name)
  const ingredientMap = new Map<string, { name: string; baseUnit: string }>()
  for (const product of ingredientRows ?? []) ingredientMap.set((product as any).id, { name: (product as any).name, baseUnit: (product as any).base_unit })
  return batches.map((batch: any) => ({
    id: batch.id,
    productName: productNames.get(recipeProduct.get(batch.recipe_id) ?? "") ?? "Finished product",
    portionsProduced: String(batch.portions_produced),
    notes: batch.notes,
    producedAt: batch.produced_at,
    ingredients: (usedRows ?? []).filter((item: any) => item.batch_id === batch.id).flatMap((item: any) => {
      const product = ingredientMap.get(item.ingredient_product_id)
      return product ? [{ name: product.name, quantityUsed: String(item.quantity_used), baseUnit: product.baseUnit }] : []
    }),
  }))
}
