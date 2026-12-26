-- Use the inventory item's recorded cost price for production costing.
-- Existing production lines with no snapshot are backfilled from the current inventory cost.
-- Future production lines snapshot the current cost price regardless of how its source was recorded.

update public.production_batch_ingredients as item
set unit_cost_snapshot = product.cost_price,
    total_cost_snapshot = round(item.quantity_used * product.cost_price, 4)
from public.products as product
where product.id = item.ingredient_product_id
  and product.business_id = item.business_id
  and item.unit_cost_snapshot is null
  and product.cost_price is not null
  and product.cost_price >= 0;

create or replace function private.snapshot_production_ingredient_cost()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_cost numeric(19,4);
begin
  select product.cost_price
    into v_cost
  from public.products as product
  where product.id = new.ingredient_product_id
    and product.business_id = new.business_id;

  if v_cost is not null and v_cost >= 0 then
    new.unit_cost_snapshot := v_cost;
    new.total_cost_snapshot := round(new.quantity_used * v_cost, 4);
  else
    new.unit_cost_snapshot := null;
    new.total_cost_snapshot := null;
  end if;
  return new;
end;
$$;

create or replace function public.get_production_batch_costs(p_business_id uuid)
returns table (
  batch_id uuid,
  ingredient_cost numeric,
  production_expenses numeric,
  total_cost numeric,
  cost_per_good_unit numeric,
  costs_complete boolean
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not private.has_finance_access(p_business_id) then
    raise exception 'Finance access is required' using errcode = '42501';
  end if;
  if not exists (
    select 1 from public.business_modules
    where business_id = p_business_id and module::text = 'production' and enabled
  ) then
    return;
  end if;

  return query
  with ingredient_totals as (
    select item.batch_id,
      count(*) as line_count,
      count(item.total_cost_snapshot) as costed_line_count,
      coalesce(sum(item.total_cost_snapshot) filter (where item.total_cost_snapshot is not null), 0)::numeric(19,4) as amount
    from public.production_batch_ingredients item
    where item.business_id = p_business_id
    group by item.batch_id
  ), expense_totals as (
    select expense.production_batch_id as batch_id,
      coalesce(sum(expense.amount), 0)::numeric(19,4) as amount
    from public.expenses expense
    where expense.business_id = p_business_id
      and expense.production_batch_id is not null
      and not expense.voided
    group by expense.production_batch_id
  )
  select batch.id,
    case when coalesce(ingredients.costed_line_count, 0) > 0
      then ingredients.amount else null end,
    coalesce(expenses.amount, 0)::numeric(19,4),
    case when coalesce(ingredients.line_count, 0) > 0
      and ingredients.line_count = ingredients.costed_line_count
      then (ingredients.amount + coalesce(expenses.amount, 0))::numeric(19,4) else null end,
    case when batch.portions_produced > 0
      and coalesce(ingredients.line_count, 0) > 0
      and ingredients.line_count = ingredients.costed_line_count
      then round((ingredients.amount + coalesce(expenses.amount, 0)) / batch.portions_produced, 4) else null end,
    (coalesce(ingredients.line_count, 0) > 0
      and ingredients.line_count = ingredients.costed_line_count)
  from public.production_batches batch
  left join ingredient_totals ingredients on ingredients.batch_id = batch.id
  left join expense_totals expenses on expenses.batch_id = batch.id
  where batch.business_id = p_business_id
  order by batch.produced_at desc
  limit 30;
end;
$$;

revoke all on function public.get_production_batch_costs(uuid)
  from public, anon, authenticated;
grant execute on function public.get_production_batch_costs(uuid)
  to authenticated;
