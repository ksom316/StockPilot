/* eslint-disable @typescript-eslint/no-explicit-any -- Supabase nested relation rows are mapped from runtime query results; generated relation types are not available here. */
import { supabase } from "@/lib/supabase"
import type { ProductionBatchCost, ProductionSuggestion, Recipe, RecipeIngredientInput, RecipeMeasurementInput } from "@/features/production/production-types"

function client() {
  if (!supabase) throw new Error("Production is not configured.")
  return supabase
}

export async function fetchRecipes(businessId: string): Promise<Recipe[]> {
  const db = client()
  const { data, error } = await db.from("recipes")
    .select("id, product_id, quantity_mode, recipe_ingredients(id, ingredient_product_id, quantity_per_serving, recipe_ingredient_measurements(recipe_unit, base_units_per_recipe_unit, conversion_accuracy))")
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
    ? await db.from("products").select("id, name, base_unit, current_quantity, cost_price_text:cost_price::text").eq("business_id", businessId).in("id", ingredientIds)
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
      const m = item.recipe_ingredient_measurements?.[0]; return product ? [{ id: item.id, ingredientProductId: item.ingredient_product_id, ingredientName: product.name, baseUnit: product.base_unit, costPerBaseUnit: String(product.cost_price_text ?? "0"), recipeUnit: m?.recipe_unit ?? product.base_unit, baseUnitsPerRecipeUnit: String(m?.base_units_per_recipe_unit ?? 1), conversionAccuracy: m?.conversion_accuracy ?? "exact", quantityPerServing: String(item.quantity_per_serving), currentQuantity: String(product.current_quantity) }] : []
    }),
    }]
  })
}

export async function saveRecipe(productId: string, mode: "exact" | "estimate", ingredients: RecipeIngredientInput[], measurements: RecipeMeasurementInput[]) {
  const { error } = await client().rpc("save_recipe", { p_product_id: productId, p_quantity_mode: mode, p_ingredients: ingredients })
  if (error) throw new Error(error.message.includes("Production module disabled") ? "Enable Recipes & Ingredient Tracking in Settings first." : `Recipe save failed: ${error.message}`)
  const { data: recipe, error: readError } = await client().from("recipes").select("id, recipe_ingredients(id, ingredient_product_id)").eq("product_id", productId).single()
  if (readError || !recipe) throw new Error("Recipe saved, but measurement settings could not be loaded. Reopen and save it again.")
  const byProduct = new Map(measurements.map(m => [m.ingredient_product_id, m]))
  const payload = (recipe.recipe_ingredients ?? []).map((item: any) => {
    const m = byProduct.get(item.ingredient_product_id)
    return m ? { recipe_ingredient_id: item.id, recipe_unit: m.recipe_unit, base_units_per_recipe_unit: m.base_units_per_recipe_unit, conversion_accuracy: m.conversion_accuracy } : null
  }).filter(Boolean)
  const { error: measurementError } = await client().rpc("save_recipe_measurements", { p_product_id: productId, p_measurements: payload })
  if (measurementError) throw new Error(`Recipe saved, but measurement conversions failed: ${measurementError.message}`)
}

export async function deleteRecipe(recipeId: string) {
  const { error } = await client().rpc("delete_recipe", { p_recipe_id: recipeId })
  if (error) throw new Error(error.message.includes("Only an owner or manager") ? "Only an owner or manager can delete recipes." : `Recipe deletion failed: ${error.message}`)
}

export async function recordProduction(recipeId: string, expectedPortions: string, totalPortions: string, wastedPortions: string, ingredients: Array<{ ingredient_product_id: string; quantity_used: string; measured_quantity: string; measurement_unit: string; measurement_accuracy: "exact" | "estimated" }>, notes: string, requestId: string) {
  const { error } = await client().rpc("record_production_with_waste", { p_recipe_id: recipeId, p_expected_portions: expectedPortions, p_total_portions: totalPortions, p_wasted_portions: wastedPortions, p_ingredients: ingredients, p_notes: notes || null, p_request_id: requestId })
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

export type ProductionHistorySort = "newest" | "oldest" | "most-made" | "least-made"
export async function fetchProductionHistory(businessId: string, page: number, pageSize: number, sort: ProductionHistorySort, productId: string, search: string) {
  const db = client()
  let recipeQuery = db.from("recipes").select("id, product_id").eq("business_id", businessId)
  if (productId) recipeQuery = recipeQuery.eq("product_id", productId)
  if (search.trim()) {
    const { data: matchingProducts, error: searchError } = await db.from("products").select("id").eq("business_id", businessId).ilike("name", `%${search.trim()}%`)
    if (searchError) throw new Error("We couldn't search production history.")
    const matchingIds = (matchingProducts ?? []).map((p: any) => p.id)
    if (!matchingIds.length) return { items: [], total: 0 }
    recipeQuery = recipeQuery.in("product_id", matchingIds)
  }
  const { data: recipeRows, error: recipeError } = await recipeQuery
  if (recipeError) throw new Error("We couldn't load production history.")
  const recipeIds = (recipeRows ?? []).map((r: any) => r.id)
  if (!recipeIds.length) return { items: [], total: 0 }
  let batchQuery = db.from("production_batches")
    .select("id, recipe_id, portions_produced, total_portions_produced, wasted_portions, expected_portions, recipe_snapshot, notes, produced_at", { count: "exact" })
    .eq("business_id", businessId).in("recipe_id", recipeIds)
  if (sort === "most-made" || sort === "least-made") batchQuery = batchQuery.order("total_portions_produced", { ascending: sort === "least-made" }).order("produced_at", { ascending: false })
  else batchQuery = batchQuery.order("produced_at", { ascending: sort === "oldest" })
  const from = (page - 1) * pageSize
  const { data, error, count } = await batchQuery.range(from, from + pageSize - 1)
  if (error) throw new Error("We couldn't load production history.")
  const batches = data ?? []
  const productIds = [...new Set((recipeRows ?? []).filter((r: any) => batches.some((b: any) => b.recipe_id === r.id)).map((r: any) => r.product_id))]
  const { data: finishedRows, error: finishedError } = productIds.length ? await db.from("products").select("id, name").eq("business_id", businessId).in("id", productIds) : { data: [], error: null }
  if (finishedError) throw new Error("We couldn't load production history.")
  const batchIds = batches.map((b: any) => b.id)
  const { data: usedRows, error: usedError } = batchIds.length ? await db.from("production_batch_ingredients").select("batch_id, ingredient_product_id, quantity_used, measured_quantity, measurement_unit, measurement_accuracy").eq("business_id", businessId).in("batch_id", batchIds) : { data: [], error: null }
  if (usedError) throw new Error("We couldn't load production history.")
  const ingredientIds = [...new Set((usedRows ?? []).map((i: any) => i.ingredient_product_id))]
  const { data: ingredientRows, error: ingredientError } = ingredientIds.length ? await db.from("products").select("id, name, base_unit").eq("business_id", businessId).in("id", ingredientIds) : { data: [], error: null }
  if (ingredientError) throw new Error("We couldn't load production history.")
  const recipeMap = new Map<string, string>((recipeRows ?? []).map((r: any) => [r.id, r.product_id]))
  const productMap = new Map<string, string>((finishedRows ?? []).map((p: any) => [p.id, p.name]))
  const materialMap = new Map<string, any>((ingredientRows ?? []).map((p: any) => [p.id, p]))
  return { total: count ?? 0, items: batches.map((batch: any) => {
    const actualRows = (usedRows ?? []).filter((i: any) => i.batch_id === batch.id)
    const snapshotIngredients = Array.isArray(batch.recipe_snapshot?.ingredients) ? batch.recipe_snapshot.ingredients : []
    const actualByProduct = new Map(actualRows.map((item: any) => [item.ingredient_product_id, item]))
    const snapshotByProduct = new Map(snapshotIngredients.map((item: any) => [item.ingredientProductId, item]))
    const ingredientIdsForBatch = [...new Set([...actualByProduct.keys(), ...snapshotByProduct.keys()])]
    return {
      id: batch.id, productName: batch.recipe_snapshot?.productName ?? productMap.get(recipeMap.get(batch.recipe_id) ?? "") ?? "Finished product",
      portionsProduced: String(batch.portions_produced), totalPortionsProduced: String(batch.total_portions_produced ?? batch.portions_produced),
      expectedPortions: batch.expected_portions == null ? null : String(batch.expected_portions),
      wastedPortions: String(batch.wasted_portions ?? 0), notes: batch.notes, producedAt: batch.produced_at,
      recipeSnapshotAvailable: Boolean(batch.recipe_snapshot),
      ingredients: ingredientIdsForBatch.flatMap((ingredientId: string) => {
        const actual = actualByProduct.get(ingredientId) as any
        const standard = snapshotByProduct.get(ingredientId) as any
        const product = materialMap.get(ingredientId)
        const name = standard?.ingredientName ?? product?.name
        const baseUnit = standard?.baseUnit ?? product?.base_unit
        if (!name || !baseUnit) return []
        const expected = standard
          ? Number(standard.quantityPerServing) * Number(standard.baseUnitsPerRecipeUnit ?? 1) * Number(batch.expected_portions ?? batch.total_portions_produced ?? batch.portions_produced)
          : null
        const used = actual ? Number(actual.quantity_used) : 0
        return [{
          name, quantityUsed: String(used), baseUnit,
          expectedQuantity: expected == null ? null : String(expected),
          variance: expected == null ? null : String(used - expected),
          measuredQuantity: actual?.measured_quantity == null ? null : String(actual.measured_quantity),
          measurementUnit: actual?.measurement_unit ?? null,
          measurementAccuracy: actual?.measurement_accuracy ?? "exact",
        }]
      })
    }
  }) }
}


export async function fetchProductionBatchCosts(businessId: string): Promise<ProductionBatchCost[]> {
  const { data, error } = await client().rpc("get_production_batch_costs", { p_business_id: businessId })
  if (error) throw new Error("We couldn't load actual production costs.")
  return (data ?? []).map((row: any) => ({
    batchId: String(row.batch_id),
    ingredientCost: row.ingredient_cost == null ? null : String(row.ingredient_cost),
    productionExpenses: String(row.production_expenses ?? "0"),
    totalCost: row.total_cost == null ? null : String(row.total_cost),
    costPerGoodUnit: row.cost_per_good_unit == null ? null : String(row.cost_per_good_unit),
    costsComplete: Boolean(row.costs_complete),
  }))
}
