-- Link existing operating expenses to production batches and preserve ingredient costs at production time.

alter table public.production_batch_ingredients
  add column unit_cost_snapshot numeric(19,4),
  add column total_cost_snapshot numeric(19,4),
  add constraint production_batch_ingredients_cost_snapshot_check
    check (
      (unit_cost_snapshot is null and total_cost_snapshot is null)
      or (unit_cost_snapshot is not null and total_cost_snapshot is not null and unit_cost_snapshot >= 0 and total_cost_snapshot >= 0)
    );

create or replace function private.snapshot_production_ingredient_cost()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_cost numeric(19,4);
  v_source public.product_cost_source;
begin
  select product.cost_price, product.cost_source
    into v_cost, v_source
  from public.products as product
  where product.id = new.ingredient_product_id
    and product.business_id = new.business_id;

  if v_source in ('manual', 'purchasing') then
    new.unit_cost_snapshot := v_cost;
    new.total_cost_snapshot := round(new.quantity_used * v_cost, 4);
  else
    new.unit_cost_snapshot := null;
    new.total_cost_snapshot := null;
  end if;
  return new;
end;
$$;

create trigger production_batch_ingredients_snapshot_cost
before insert on public.production_batch_ingredients
for each row execute function private.snapshot_production_ingredient_cost();

alter table public.expenses
  add column production_batch_id uuid,
  add constraint expenses_production_batch_fk
    foreign key (business_id, production_batch_id)
    references public.production_batches (business_id, id)
    on delete set null (production_batch_id);

create index expenses_business_production_batch_idx
  on public.expenses (business_id, production_batch_id)
  where production_batch_id is not null;

create function public.create_expense_for_production_batch(
  p_business_id uuid,
  p_category_id uuid,
  p_amount numeric,
  p_expense_date date,
  p_description text,
  p_notes text default null,
  p_production_batch_id uuid default null
)
returns public.expenses
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_expense public.expenses%rowtype;
  v_actor uuid := auth.uid();
begin
  if v_actor is null or auth.role() <> 'authenticated'
    or not private.has_finance_access(p_business_id) then
    raise exception 'Finance access is required' using errcode = '42501';
  end if;

  if p_production_batch_id is not null and not exists (
    select 1 from public.business_modules
    where business_id = p_business_id and module::text = 'production' and enabled
  ) then
    raise exception 'Production module is not enabled for this workspace' using errcode = '22023';
  end if;

  if p_production_batch_id is not null and not exists (
    select 1 from public.production_batches batch
    where batch.id = p_production_batch_id
      and batch.business_id = p_business_id
  ) then
    raise exception 'Production batch is unavailable for this workspace'
      using errcode = '22023';
  end if;

  v_expense := public.create_expense(
    p_business_id, p_category_id, p_amount, p_expense_date,
    p_description, p_notes
  );

  if p_production_batch_id is not null then
    update public.expenses
    set production_batch_id = p_production_batch_id
    where id = v_expense.id and business_id = p_business_id
    returning * into v_expense;

    insert into public.expense_audit (
      business_id, expense_id, action, actor_user_id, before_data, after_data
    ) values (
      p_business_id, v_expense.id, 'updated', v_actor,
      (to_jsonb(v_expense) - 'production_batch_id') || jsonb_build_object('production_batch_id', null),
      to_jsonb(v_expense)
    );
  end if;

  return v_expense;
end;
$$;

create function public.get_production_batch_options(p_business_id uuid)
returns table (
  batch_id uuid,
  product_name text,
  produced_at timestamptz,
  portions_produced numeric,
  total_portions_produced numeric,
  wasted_portions numeric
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
  select batch.id, product.name, batch.produced_at, batch.portions_produced,
    batch.total_portions_produced, batch.wasted_portions
  from public.production_batches batch
  join public.recipes recipe on recipe.id = batch.recipe_id and recipe.business_id = p_business_id
  join public.products product on product.id = recipe.product_id and product.business_id = p_business_id
  where batch.business_id = p_business_id
  order by batch.produced_at desc
  limit 50;
end;
$$;

create function public.get_production_batch_costs(p_business_id uuid)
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
    select item.batch_id, count(*) as line_count,
      count(item.total_cost_snapshot) as costed_line_count,
      coalesce(sum(item.total_cost_snapshot), 0)::numeric(19,4) as amount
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
    case when coalesce(ingredients.line_count, 0) = coalesce(ingredients.costed_line_count, 0)
      and coalesce(ingredients.line_count, 0) > 0 then ingredients.amount else null end,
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

revoke all on function public.create_expense_for_production_batch(uuid,uuid,numeric,date,text,text,uuid)
  from public, anon, authenticated;
revoke all on function public.get_production_batch_options(uuid)
  from public, anon, authenticated;
revoke all on function public.get_production_batch_costs(uuid)
  from public, anon, authenticated;
grant execute on function public.create_expense_for_production_batch(uuid,uuid,numeric,date,text,text,uuid)
  to authenticated;
grant execute on function public.get_production_batch_options(uuid)
  to authenticated;
grant execute on function public.get_production_batch_costs(uuid)
  to authenticated;
