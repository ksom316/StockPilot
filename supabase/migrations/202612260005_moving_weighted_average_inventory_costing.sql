-- Moving weighted-average inventory valuation.
--
-- Production batches retain their own actual costs. Inventory movements carry
-- cost snapshots, and product.cost_price becomes the current moving average.
-- Replaying the cost ledger also lets a later production-expense edit/void
-- update the average and the sale-time cost snapshots that followed that batch.

alter table public.inventory_movements
  add column costing_sequence bigint,
  add column unit_cost_snapshot numeric(19,4),
  add column total_cost_snapshot numeric(19,4),
  add column cost_source_snapshot public.product_cost_source,
  add constraint inventory_movements_cost_snapshot_pair_check
    check (
      (unit_cost_snapshot is null and total_cost_snapshot is null)
      or (
        unit_cost_snapshot is not null and total_cost_snapshot is not null
        and unit_cost_snapshot >= 0 and total_cost_snapshot >= 0
      )
    );

-- Existing movements must replay in their original transaction order, not in
-- arbitrary physical row order. Future rows continue the same sequence.
with ordered_movements as (
  select id, row_number() over (order by created_at, id) as sequence_number
  from public.inventory_movements
)
update public.inventory_movements movement
set costing_sequence = ordered_movements.sequence_number
from ordered_movements
where ordered_movements.id = movement.id;

create sequence public.inventory_movements_costing_sequence_seq;
select setval(
  'public.inventory_movements_costing_sequence_seq',
  coalesce((select max(costing_sequence) from public.inventory_movements), 0) + 1,
  false
);
alter sequence public.inventory_movements_costing_sequence_seq
  owned by public.inventory_movements.costing_sequence;
alter table public.inventory_movements
  alter column costing_sequence set default nextval('public.inventory_movements_costing_sequence_seq');

create unique index inventory_movements_costing_sequence_idx
  on public.inventory_movements (costing_sequence);
create index inventory_movements_product_costing_sequence_idx
  on public.inventory_movements (product_id, costing_sequence);

alter table public.sale_items
  drop constraint sale_items_estimated_cost_pair_check,
  add constraint sale_items_estimated_cost_pair_check check (
    (estimated_unit_cost_basis is null and estimated_cost_source is null)
    or (
      estimated_unit_cost_basis is not null
      and estimated_unit_cost_basis >= 0
      and estimated_cost_source in ('manual', 'purchasing', 'production', 'weighted_average')
    )
  );

create table public.product_costing_opening_balances (
  business_id uuid not null,
  product_id uuid primary key,
  opening_sequence bigint not null,
  opening_quantity numeric(18,3) not null check (opening_quantity >= 0),
  opening_value numeric(19,4),
  opening_cost_known boolean not null,
  opening_cost_source public.product_cost_source not null,
  created_at timestamptz not null default now(),
  constraint product_costing_opening_value_check check (
    (opening_cost_known and opening_value is not null and opening_value >= 0)
    or (not opening_cost_known and opening_value is null)
  ),
  constraint product_costing_opening_product_fk
    foreign key (business_id, product_id)
    references public.products (business_id, id) on delete cascade
);

alter table public.product_costing_opening_balances enable row level security;
revoke all on public.product_costing_opening_balances from public, anon, authenticated;

-- Existing products whose complete stock-in history consists of Purchasing
-- and/or Production movements can be replayed from zero. Other products start
-- from their current known cost (or remain explicitly uncosted).
with positive_movements as (
  select
    movement.product_id,
    movement.quantity,
    movement.source_type::text as source_type,
    case
      when movement.source_type::text = 'purchasing' then (
        select item.unit_cost
        from public.purchase_items item
        where item.purchase_id = movement.source_reference
          and item.product_id = movement.product_id
          and item.business_id = movement.business_id
        limit 1
      )
      when movement.source_type::text = 'production'
        and movement.movement_type = 'stock_in' then (
          select case
            when count(*) > 0 and count(item.total_cost_snapshot) = count(*) then
              round((
                coalesce(sum(item.total_cost_snapshot), 0)
                + coalesce((
                    select sum(expense.amount)
                    from public.expenses expense
                    where expense.production_batch_id = movement.source_reference
                      and expense.business_id = movement.business_id
                      and not expense.voided
                  ), 0)
              ) / movement.quantity, 4)
            else null
          end
          from public.production_batch_ingredients item
          where item.batch_id = movement.source_reference
            and item.business_id = movement.business_id
        )
      when movement.source_type::text in ('manual', 'system')
        and product.cost_source <> 'unknown' then product.cost_price
      else null
    end as unit_cost
  from public.inventory_movements movement
  join public.products product
    on product.id = movement.product_id
   and product.business_id = movement.business_id
  where movement.quantity > 0
),
inbound_summary as (
  select
    product_id,
    count(*) as movement_count,
    count(unit_cost) as costed_count,
    count(distinct source_type) as source_count,
    min(source_type) as only_source,
    sum(quantity) as inbound_quantity,
    sum(quantity * unit_cost) as inbound_value
  from positive_movements
  group by product_id
),
movement_totals as (
  select product_id, sum(quantity) as net_quantity
  from public.inventory_movements
  group by product_id
),
opening_values as (
  select
    product.id as product_id,
    product.business_id,
    product.current_quantity,
    case
      when product.current_quantity = 0 then 0::numeric
      when coalesce(movement_totals.net_quantity, 0) = product.current_quantity
        and coalesce(inbound_summary.movement_count, 0) > 0
        and inbound_summary.movement_count = inbound_summary.costed_count
        and inbound_summary.inbound_quantity > 0
        then round(inbound_summary.inbound_value / inbound_summary.inbound_quantity, 4)
      when product.cost_source <> 'unknown' then product.cost_price
      else null
    end as unit_cost,
    case
      when product.current_quantity = 0 then true
      when coalesce(movement_totals.net_quantity, 0) = product.current_quantity
        and coalesce(inbound_summary.movement_count, 0) > 0
        and inbound_summary.movement_count = inbound_summary.costed_count
        and inbound_summary.inbound_quantity > 0 then true
      when product.cost_source <> 'unknown' then true
      else false
    end as cost_known,
    case
      when product.current_quantity = 0 then product.cost_source
      when coalesce(movement_totals.net_quantity, 0) = product.current_quantity
        and coalesce(inbound_summary.movement_count, 0) > 0
        and inbound_summary.movement_count = inbound_summary.costed_count
        and inbound_summary.inbound_quantity > 0 then
          case
            when inbound_summary.movement_count > 1 then 'weighted_average'::public.product_cost_source
            when inbound_summary.only_source = 'production' then 'production'::public.product_cost_source
            when inbound_summary.only_source = 'purchasing' then 'purchasing'::public.product_cost_source
            when inbound_summary.only_source = 'manual' then 'manual'::public.product_cost_source
            else product.cost_source
          end
      when product.cost_source <> 'unknown' then product.cost_source
      else 'unknown'::public.product_cost_source
    end as cost_source,
    coalesce(inbound_summary.movement_count, 0) as inbound_count,
    coalesce(inbound_summary.costed_count, 0) as costed_count,
    coalesce(inbound_summary.source_count, 0) as source_count,
    coalesce(movement_totals.net_quantity, 0) as net_quantity
  from public.products product
  left join inbound_summary on inbound_summary.product_id = product.id
  left join movement_totals on movement_totals.product_id = product.id
)
insert into public.product_costing_opening_balances (
  business_id, product_id, opening_sequence, opening_quantity,
  opening_value, opening_cost_known, opening_cost_source
)
select
  opening.business_id,
  opening.product_id,
  case
    when opening.current_quantity = 0 then 0
    when opening.net_quantity = opening.current_quantity
      and opening.inbound_count = opening.costed_count
      and opening.inbound_count > 0
      and opening.source_count > 0
      and not exists (
        select 1
        from positive_movements movement
        where movement.product_id = opening.product_id
          and movement.source_type not in ('purchasing', 'production')
      )
      then 0
    else coalesce((select max(costing_sequence) from public.inventory_movements), 0)
  end,
  case
    when opening.current_quantity = 0 then 0
    when opening.net_quantity = opening.current_quantity
      and opening.inbound_count = opening.costed_count
      and opening.inbound_count > 0
      and opening.source_count > 0
      and not exists (
        select 1
        from positive_movements movement
        where movement.product_id = opening.product_id
          and movement.source_type not in ('purchasing', 'production')
      )
      then 0
    else opening.current_quantity
  end,
  case
    when opening.current_quantity = 0 then 0
    when opening.net_quantity = opening.current_quantity
      and opening.inbound_count = opening.costed_count
      and opening.inbound_count > 0
      and opening.source_count > 0
      and not exists (
        select 1
        from positive_movements movement
        where movement.product_id = opening.product_id
          and movement.source_type not in ('purchasing', 'production')
      )
      then 0
    when opening.cost_known then round(opening.current_quantity * opening.unit_cost, 4)
    else null
  end,
  case
    when opening.current_quantity = 0 then true
    when opening.net_quantity = opening.current_quantity
      and opening.inbound_count = opening.costed_count
      and opening.inbound_count > 0
      and opening.source_count > 0
      and not exists (
        select 1
        from positive_movements movement
        where movement.product_id = opening.product_id
          and movement.source_type not in ('purchasing', 'production')
      )
      then true
    else opening.cost_known
  end,
  case
    when opening.current_quantity = 0 then opening.cost_source
    when opening.net_quantity = opening.current_quantity
      and opening.inbound_count = opening.costed_count
      and opening.inbound_count > 0
      and opening.source_count > 0
      and not exists (
        select 1
        from positive_movements movement
        where movement.product_id = opening.product_id
          and movement.source_type not in ('purchasing', 'production')
      )
      then 'unknown'::public.product_cost_source
    else opening.cost_source
  end
from opening_values opening;

-- Keep the current product cost aligned with the opening valuation for products
-- that could not be replayed from a complete, known-cost movement history.
update public.products product
set cost_price = round(opening.opening_value / nullif(opening.opening_quantity, 0), 4),
    cost_source = opening.opening_cost_source
from public.product_costing_opening_balances opening
where opening.product_id = product.id
  and opening.opening_quantity > 0
  and opening.opening_cost_known
  and opening.opening_sequence > 0;

create or replace function private.track_manual_product_cost()
returns trigger
language plpgsql
set search_path = ''
as $basis$
begin
  if coalesce(current_setting('basis.internal_cost_update', true), 'off') = 'on'
    or coalesce(current_setting('basis.purchase_cost_update', true), 'off') = 'on' then
    return new;
  end if;

  if tg_op = 'INSERT' then
    if (select auth.uid()) is not null then
      new.cost_source := 'manual';
    end if;
  elsif new.cost_price is distinct from old.cost_price
    and new.cost_source = old.cost_source
    and (select auth.uid()) is not null then
    new.cost_source := 'manual';
  end if;
  return new;
end;
$basis$;

create or replace function private.mark_received_cost_known()
returns trigger
language plpgsql
security definer
set search_path = ''
as $basis$
begin
  -- Mark the entire receipt transaction so the legacy record_purchase()
  -- update of cost_price is not mistaken for a user's manual cost edit.
  -- The movement valuation trigger will calculate the actual weighted average.
  perform set_config('basis.purchase_cost_update', 'on', true);
  perform set_config('basis.internal_cost_update', 'on', true);
  update public.products
  set cost_price = new.unit_cost,
      cost_source = 'purchasing'
  where id = new.product_id
    and business_id = new.business_id;
  perform set_config('basis.internal_cost_update', 'off', true);
  return new;
end;
$basis$;

create or replace function private.initialize_product_costing_opening_balance()
returns trigger
language plpgsql
security definer
set search_path = ''
as $basis$
begin
  insert into public.product_costing_opening_balances (
    business_id, product_id, opening_sequence, opening_quantity,
    opening_value, opening_cost_known, opening_cost_source
  ) values (
    new.business_id,
    new.id,
    coalesce((select max(costing_sequence) from public.inventory_movements), 0),
    new.current_quantity,
    case when new.current_quantity = 0 then 0
      when new.cost_source <> 'unknown' then round(new.current_quantity * new.cost_price, 4)
      else null end,
    (new.current_quantity = 0 or new.cost_source <> 'unknown'),
    new.cost_source
  );
  return new;
end;
$basis$;

create trigger products_initialize_costing_balance
after insert on public.products
for each row execute function private.initialize_product_costing_opening_balance();

create or replace function private.reset_product_costing_opening_balance()
returns trigger
language plpgsql
security definer
set search_path = ''
as $basis$
begin
  if coalesce(current_setting('basis.internal_cost_update', true), 'off') = 'on'
    or new.cost_source <> 'manual'
    or new.cost_price is not distinct from old.cost_price then
    return new;
  end if;

  insert into public.product_costing_opening_balances (
    business_id, product_id, opening_sequence, opening_quantity,
    opening_value, opening_cost_known, opening_cost_source
  ) values (
    new.business_id,
    new.id,
    coalesce((select max(costing_sequence) from public.inventory_movements), 0),
    new.current_quantity,
    round(new.current_quantity * new.cost_price, 4),
    true,
    'manual'
  )
  on conflict (product_id) do update set
    business_id = excluded.business_id,
    opening_sequence = excluded.opening_sequence,
    opening_quantity = excluded.opening_quantity,
    opening_value = excluded.opening_value,
    opening_cost_known = true,
    opening_cost_source = 'manual',
    created_at = now();

  return new;
end;
$basis$;

create trigger products_reset_costing_balance_after_manual_cost
after update of cost_price on public.products
for each row execute function private.reset_product_costing_opening_balance();

create or replace function private.rebuild_product_weighted_average(p_product_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $basis$
declare
  v_product public.products%rowtype;
  v_opening public.product_costing_opening_balances%rowtype;
  v_movement public.inventory_movements%rowtype;
  v_quantity numeric(18,3);
  v_value numeric(19,4);
  v_known boolean;
  v_source public.product_cost_source;
  v_unit_cost numeric(19,4);
  v_total_cost numeric(19,4);
  v_batch_line_count bigint;
  v_batch_costed_count bigint;
  v_batch_material_cost numeric(19,4);
  v_batch_expense_cost numeric(19,4);
  v_previous_setting text := current_setting('basis.internal_cost_update', true);
begin
  select * into v_product
  from public.products
  where id = p_product_id
  for update;

  if not found then return; end if;

  select * into v_opening
  from public.product_costing_opening_balances
  where product_id = p_product_id
  for update;

  if not found then return; end if;

  v_quantity := v_opening.opening_quantity;
  v_value := v_opening.opening_value;
  v_known := v_opening.opening_cost_known;
  v_source := v_opening.opening_cost_source;

  for v_movement in
    select *
    from public.inventory_movements
    where product_id = p_product_id
      and costing_sequence > v_opening.opening_sequence
    order by costing_sequence
  loop
    v_unit_cost := null;
    v_total_cost := null;

    if v_movement.quantity > 0 then
      if v_movement.source_type::text = 'purchasing' then
        select item.unit_cost
        into v_unit_cost
        from public.purchase_items item
        where item.purchase_id = v_movement.source_reference
          and item.product_id = v_movement.product_id
          and item.business_id = v_movement.business_id
        limit 1;

      elsif v_movement.source_type::text = 'production'
        and v_movement.movement_type = 'stock_in' then
        select count(*), count(item.total_cost_snapshot),
          coalesce(sum(item.total_cost_snapshot), 0)::numeric(19,4)
        into v_batch_line_count, v_batch_costed_count, v_batch_material_cost
        from public.production_batch_ingredients item
        where item.batch_id = v_movement.source_reference
          and item.business_id = v_movement.business_id;

        select coalesce(sum(expense.amount), 0)::numeric(19,4)
        into v_batch_expense_cost
        from public.expenses expense
        where expense.production_batch_id = v_movement.source_reference
          and expense.business_id = v_movement.business_id
          and not expense.voided;

        if v_batch_line_count > 0 and v_batch_line_count = v_batch_costed_count then
          v_unit_cost := round(
            (v_batch_material_cost + coalesce(v_batch_expense_cost, 0))
            / v_movement.quantity, 4
          );
        end if;

      else
        if v_quantity > 0 and v_known then
          v_unit_cost := round(v_value / v_quantity, 4);
        elsif v_quantity = 0 and v_source <> 'unknown' then
          v_unit_cost := coalesce(v_movement.unit_cost_snapshot, v_product.cost_price);
        elsif v_movement.unit_cost_snapshot is not null then
          v_unit_cost := v_movement.unit_cost_snapshot;
        end if;
      end if;

      if v_unit_cost is null then
        v_known := false;
        v_value := null;
        v_source := 'unknown';
      else
        v_total_cost := round(v_movement.quantity * v_unit_cost, 4);
        if v_quantity = 0 then
          v_value := v_total_cost;
          v_known := true;
          v_source := case
            when v_movement.source_type::text = 'purchasing' then 'purchasing'::public.product_cost_source
            when v_movement.source_type::text = 'production' then 'production'::public.product_cost_source
            else v_source
          end;
        elsif v_known then
          v_value := round(v_value + v_total_cost, 4);
          v_source := 'weighted_average';
        else
          v_value := null;
          v_source := 'unknown';
        end if;
      end if;

      v_quantity := v_quantity + v_movement.quantity;

    else
      if v_quantity > 0 and v_known then
        v_unit_cost := round(v_value / v_quantity, 4);
        v_total_cost := round(abs(v_movement.quantity) * v_unit_cost, 4);
        v_value := greatest(round(v_value - v_total_cost, 4), 0);
        v_quantity := v_quantity + v_movement.quantity;
        if v_quantity = 0 then
          v_value := 0;
        end if;
      else
        v_quantity := v_quantity + v_movement.quantity;
        if v_quantity = 0 then
          v_value := 0;
          v_known := true;
        end if;
      end if;
    end if;

    update public.inventory_movements
    set unit_cost_snapshot = v_unit_cost,
        total_cost_snapshot = v_total_cost,
        cost_source_snapshot = case
          when v_unit_cost is null then null else v_source end
    where id = v_movement.id;

    -- Sale-item cost is captured by record_sale at the moment of sale.
    -- Replaying inventory after a later receipt or production-expense edit must
    -- never rewrite historical sale snapshots.
  end loop;

  if v_quantity <> v_product.current_quantity then
    raise exception 'Inventory cost history does not match the current stock quantity for product %', p_product_id
      using errcode = '23514';
  end if;

  perform set_config('basis.internal_cost_update', 'on', true);

  if v_quantity > 0 and v_known then
    update public.products
    set cost_price = round(v_value / v_quantity, 4),
        cost_source = v_source
    where id = p_product_id;
  elsif v_quantity > 0 then
    update public.products
    set cost_source = 'unknown'
    where id = p_product_id;
  else
    update public.products
    set cost_source = v_source
    where id = p_product_id;
  end if;

  perform set_config('basis.internal_cost_update', coalesce(v_previous_setting, 'off'), true);
end;
$basis$;

create or replace function private.rebuild_product_weighted_average_after_movement()
returns trigger
language plpgsql
security definer
set search_path = ''
as $basis$
declare
  v_unit_cost numeric(19,4);
  v_cost_source public.product_cost_source;
begin
  perform private.rebuild_product_weighted_average(new.product_id);

  -- Capture the sale-time average only after the movement has been valued.
  -- Later ledger replays intentionally leave this immutable snapshot alone.
  if new.source_type::text = 'sales' and new.source_reference is not null then
    select movement.unit_cost_snapshot, movement.cost_source_snapshot
      into v_unit_cost, v_cost_source
    from public.inventory_movements movement
    where movement.id = new.id;

    update public.sale_items
    set estimated_unit_cost_basis = v_unit_cost,
        estimated_cost_source = case
          when v_unit_cost is null then null else v_cost_source
        end
    where sale_id = new.source_reference
      and product_id = new.product_id
      and business_id = new.business_id;
  end if;

  return new;
end;
$basis$;

create trigger inventory_movements_rebuild_weighted_average
after insert on public.inventory_movements
for each row execute function private.rebuild_product_weighted_average_after_movement();

-- Once any finished stock has been sold after a batch, its linked costs are
-- locked. This prevents a late expense edit from changing the cost basis of
-- stock already sold while leaving immutable sale snapshots untouched.
create or replace function private.prevent_late_production_cost_changes()
returns trigger
language plpgsql
security definer
set search_path = ''
as $basis$
declare
  v_batch_id uuid;
  v_product_id uuid;
  v_produced_at timestamptz;
begin
  for v_batch_id in
    select distinct batch_id
    from unnest(array[
      case when tg_op <> 'INSERT' then old.production_batch_id else null end,
      case when tg_op <> 'DELETE' then new.production_batch_id else null end
    ]) as batch_id
    where batch_id is not null
  loop
    select recipe.product_id, batch.produced_at
      into v_product_id, v_produced_at
    from public.production_batches batch
    join public.recipes recipe
      on recipe.id = batch.recipe_id
     and recipe.business_id = batch.business_id
    where batch.id = v_batch_id;

    if exists (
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

create trigger expenses_prevent_late_production_cost_changes
before insert or delete
on public.expenses
for each row execute function private.prevent_late_production_cost_changes();

create trigger expenses_prevent_late_production_cost_updates
before update of production_batch_id, amount, voided
on public.expenses
for each row execute function private.prevent_late_production_cost_changes();

create or replace function private.rebuild_production_cost_after_expense_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $basis$
declare
  v_old_product_id uuid;
  v_new_product_id uuid;
begin
  if tg_op = 'UPDATE' and old.production_batch_id is not null then
    select recipe.product_id into v_old_product_id
    from public.production_batches batch
    join public.recipes recipe
      on recipe.id = batch.recipe_id and recipe.business_id = batch.business_id
    where batch.id = old.production_batch_id;
  end if;

  if new.production_batch_id is not null then
    select recipe.product_id into v_new_product_id
    from public.production_batches batch
    join public.recipes recipe
      on recipe.id = batch.recipe_id and recipe.business_id = batch.business_id
    where batch.id = new.production_batch_id;
  end if;

  if v_old_product_id is not null then
    perform private.rebuild_product_weighted_average(v_old_product_id);
  end if;

  if v_new_product_id is not null
    and v_new_product_id is distinct from v_old_product_id then
    perform private.rebuild_product_weighted_average(v_new_product_id);
  end if;

  return new;
end;
$basis$;

create trigger expenses_rebuild_production_inventory_cost
after insert or update of production_batch_id, amount, voided
on public.expenses
for each row execute function private.rebuild_production_cost_after_expense_change();

revoke all on function private.rebuild_product_weighted_average(uuid)
  from public, anon, authenticated;
revoke all on function private.initialize_product_costing_opening_balance()
  from public, anon, authenticated;
revoke all on function private.reset_product_costing_opening_balance()
  from public, anon, authenticated;
revoke all on function private.rebuild_product_weighted_average_after_movement()
  from public, anon, authenticated;
revoke all on function private.rebuild_production_cost_after_expense_change()
  from public, anon, authenticated;

-- Replay complete historical Purchasing/Production flows now that the valuation
-- engine is installed. This also initializes finished products such as goods
-- already produced before this migration was applied.
do $basis$
declare
  v_product_id uuid;
begin
  for v_product_id in
    select opening.product_id
    from public.product_costing_opening_balances opening
    where opening.opening_sequence = 0
    order by opening.product_id
  loop
    perform private.rebuild_product_weighted_average(v_product_id);
  end loop;
end;
$basis$;

-- Populate sale-time cost snapshots for sales recorded before this migration.
-- Future sales are captured by the inventory-movement trigger above.
update public.sale_items item
set estimated_unit_cost_basis = movement.unit_cost_snapshot,
    estimated_cost_source = movement.cost_source_snapshot
from public.inventory_movements movement
where movement.source_type::text = 'sales'
  and movement.source_reference = item.sale_id
  and movement.product_id = item.product_id
  and movement.business_id = item.business_id
  and item.estimated_unit_cost_basis is null;

comment on column public.products.cost_price is
  'Current moving weighted-average inventory cost per base unit. Historical sale and movement costs are snapshotted separately.';
comment on column public.inventory_movements.unit_cost_snapshot is
  'Moving weighted-average unit cost applied to this inventory movement when it was valued.';
comment on column public.inventory_movements.total_cost_snapshot is
  'Inventory value added or removed by this movement at its recorded moving-average cost.';
comment on table public.product_costing_opening_balances is
  'Starting quantity and value for the replayable inventory cost ledger; internal-only.';
