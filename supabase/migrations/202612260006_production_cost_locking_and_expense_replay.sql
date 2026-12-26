-- Serialize production-cost changes against sales of the finished product.
-- Rebuild inventory valuation when a linked production expense is inserted,
-- edited, voided, moved to another batch, or deleted.

create or replace function private.prevent_late_production_cost_changes()
returns trigger
language plpgsql
security definer
set search_path = ''
as $basis$
declare
  v_batch_ids uuid[];
  v_batch_id uuid;
  v_product_id uuid;
  v_produced_at timestamptz;
begin
  if tg_op = 'INSERT' then
    v_batch_ids := array[new.production_batch_id];
  elsif tg_op = 'DELETE' then
    v_batch_ids := array[old.production_batch_id];
  else
    v_batch_ids := array[old.production_batch_id, new.production_batch_id];
  end if;

  -- record_sale() takes this same product row lock before writing its movement.
  for v_product_id in
    select distinct recipe.product_id
    from public.production_batches batch
    join public.recipes recipe
      on recipe.id = batch.recipe_id
     and recipe.business_id = batch.business_id
    where batch.id = any(array_remove(v_batch_ids, null))
    order by recipe.product_id
  loop
    perform 1
    from public.products product
    where product.id = v_product_id
    for update;
  end loop;

  for v_batch_id in
    select distinct batch_id
    from unnest(array_remove(v_batch_ids, null)) as batch_id
  loop
    select recipe.product_id, batch.produced_at
      into v_product_id, v_produced_at
    from public.production_batches batch
    join public.recipes recipe
      on recipe.id = batch.recipe_id
     and recipe.business_id = batch.business_id
    where batch.id = v_batch_id;

    if v_product_id is not null and exists (
      select 1
      from public.inventory_movements movement
      where movement.product_id = v_product_id
        and movement.source_type::text = 'sales'
        and movement.created_at >= v_produced_at
    ) then
      raise exception 'Production costs cannot be changed after finished stock has been sold'
        using errcode = '23514';
    end if;
  end loop;

  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$basis$;

create or replace function private.rebuild_production_cost_after_expense_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $basis$
declare
  v_batch_ids uuid[];
  v_product_id uuid;
begin
  if tg_op = 'INSERT' then
    v_batch_ids := array[new.production_batch_id];
  elsif tg_op = 'DELETE' then
    v_batch_ids := array[old.production_batch_id];
  else
    v_batch_ids := array[old.production_batch_id, new.production_batch_id];
  end if;

  -- Lock all affected finished products in UUID order, then replay their ledgers.
  for v_product_id in
    select distinct recipe.product_id
    from public.production_batches batch
    join public.recipes recipe
      on recipe.id = batch.recipe_id
     and recipe.business_id = batch.business_id
    where batch.id = any(array_remove(v_batch_ids, null))
    order by recipe.product_id
  loop
    perform 1
    from public.products product
    where product.id = v_product_id
    for update;

    perform private.rebuild_product_weighted_average(v_product_id);
  end loop;

  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$basis$;

drop trigger if exists expenses_rebuild_production_inventory_cost on public.expenses;

create trigger expenses_rebuild_production_inventory_cost
after insert or update of production_batch_id, amount, voided or delete
on public.expenses
for each row
execute function private.rebuild_production_cost_after_expense_change();

revoke all on function private.prevent_late_production_cost_changes()
  from public, anon, authenticated;
revoke all on function private.rebuild_production_cost_after_expense_change()
  from public, anon, authenticated;
