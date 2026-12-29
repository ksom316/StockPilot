-- Preserve the standard recipe as it existed when each production run was recorded.
-- Older batches intentionally remain NULL: the current recipe cannot reliably
-- reconstruct what their standard quantities were at the time.

alter table public.production_batches
  add column recipe_snapshot jsonb;

create or replace function private.capture_production_recipe_snapshot()
returns trigger
language plpgsql
security definer
set search_path = ''
as $basis$
declare
  v_snapshot jsonb;
begin
  select jsonb_build_object(
    'quantityMode', r.quantity_mode,
    'productName', finished.name,
    'outputUnit', finished.base_unit,
    'ingredients', coalesce((
      select jsonb_agg(jsonb_build_object(
        'ingredientProductId', i.ingredient_product_id,
        'ingredientName', material.name,
        'baseUnit', material.base_unit,
        'quantityPerServing', i.quantity_per_serving,
        'recipeUnit', coalesce(m.recipe_unit, material.base_unit),
        'baseUnitsPerRecipeUnit', coalesce(m.base_units_per_recipe_unit, 1),
        'conversionAccuracy', coalesce(m.conversion_accuracy, 'exact')
      ) order by material.name)
      from public.recipe_ingredients i
      join public.products material
        on material.id = i.ingredient_product_id
       and material.business_id = i.business_id
      left join public.recipe_ingredient_measurements m
        on m.recipe_ingredient_id = i.id
      where i.business_id = new.business_id
        and i.recipe_id = new.recipe_id
    ), '[]'::jsonb)
  )
  into v_snapshot
  from public.recipes r
  join public.products finished
    on finished.id = r.product_id
   and finished.business_id = r.business_id
  where r.id = new.recipe_id
    and r.business_id = new.business_id;

  if v_snapshot is null then
    raise exception 'Recipe snapshot could not be captured'
      using errcode = '23503';
  end if;

  new.recipe_snapshot := v_snapshot;
  return new;
end;
$basis$;

create trigger production_batches_capture_recipe_snapshot
before insert on public.production_batches
for each row execute function private.capture_production_recipe_snapshot();

comment on column public.production_batches.recipe_snapshot is
  'Immutable standard recipe and ingredient measurement snapshot captured when this production batch is created. NULL means the batch predates snapshot tracking.';

create or replace function private.prevent_production_recipe_snapshot_change()
returns trigger
language plpgsql
set search_path = ''
as $basis$
begin
  if old.recipe_snapshot is distinct from new.recipe_snapshot then
    raise exception 'A production recipe snapshot cannot be changed'
      using errcode = '23514';
  end if;
  return new;
end;
$basis$;

create trigger production_batches_recipe_snapshot_immutable
before update of recipe_snapshot on public.production_batches
for each row execute function private.prevent_production_recipe_snapshot_change();
