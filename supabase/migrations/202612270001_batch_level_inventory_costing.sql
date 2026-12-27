-- Batch-level finished inventory valuation and selectable sales allocations.
-- Existing on-hand stock is kept as one clearly-labelled opening lot because
-- historical sales cannot reliably be attributed to individual old production runs.

create table public.inventory_batches (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null,
  product_id uuid not null,
  source_type text not null check (source_type in ('opening', 'production', 'purchasing', 'manual', 'system')),
  source_reference uuid,
  label text not null check (length(btrim(label)) between 1 and 200),
  received_at timestamptz not null default now(),
  initial_quantity numeric(18,3) not null check (initial_quantity > 0),
  remaining_quantity numeric(18,3) not null check (remaining_quantity >= 0 and remaining_quantity <= initial_quantity),
  unit_cost numeric(19,4),
  cost_known boolean not null,
  created_at timestamptz not null default now(),
  constraint inventory_batches_cost_check check (
    (cost_known and unit_cost is not null and unit_cost >= 0)
    or (not cost_known and unit_cost is null)
  ),
  constraint inventory_batches_product_fk foreign key (business_id, product_id)
    references public.products (business_id, id) on delete restrict,
  constraint inventory_batches_id_business_key unique (business_id, id)
);

create index inventory_batches_available_idx
  on public.inventory_batches (business_id, product_id, received_at, id)
  where remaining_quantity > 0;

create unique index inventory_batches_source_key
  on public.inventory_batches (business_id, product_id, source_type, source_reference)
  where source_reference is not null;

create table public.sale_item_batch_allocations (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null,
  sale_id uuid not null,
  sale_item_id uuid not null references public.sale_items(id) on delete restrict,
  product_id uuid not null,
  batch_id uuid not null,
  quantity numeric(18,3) not null check (quantity > 0),
  unit_cost_snapshot numeric(19,4),
  total_cost_snapshot numeric(19,4),
  revenue_snapshot numeric(19,4) not null check (revenue_snapshot >= 0),
  profit_snapshot numeric(19,4),
  created_at timestamptz not null default now(),
  constraint sale_batch_allocation_cost_check check (
    (unit_cost_snapshot is null and total_cost_snapshot is null and profit_snapshot is null)
    or (unit_cost_snapshot is not null and total_cost_snapshot is not null
      and unit_cost_snapshot >= 0 and total_cost_snapshot >= 0)
  ),
  constraint sale_batch_allocation_sale_fk foreign key (business_id, sale_id)
    references public.sales (business_id, id) on delete restrict,
  constraint sale_batch_allocation_product_fk foreign key (business_id, product_id)
    references public.products (business_id, id) on delete restrict,
  constraint sale_batch_allocation_batch_fk foreign key (business_id, batch_id)
    references public.inventory_batches (business_id, id) on delete restrict
);

create unique index sale_items_business_sale_item_unique_idx
  on public.sale_items (business_id, sale_id, id);

alter table public.sale_item_batch_allocations
  drop constraint sale_item_batch_allocations_sale_item_id_fkey,
  add constraint sale_batch_allocation_sale_item_fk
    foreign key (business_id, sale_id, sale_item_id)
    references public.sale_items (business_id, sale_id, id) on delete restrict;

create index sale_item_batch_allocations_sale_idx
  on public.sale_item_batch_allocations (sale_id, sale_item_id);
create index sale_item_batch_allocations_batch_idx
  on public.sale_item_batch_allocations (batch_id, created_at);

alter table public.inventory_batches enable row level security;
alter table public.sale_item_batch_allocations enable row level security;
revoke all on public.inventory_batches, public.sale_item_batch_allocations from public, anon, authenticated;
grant select on public.inventory_batches, public.sale_item_batch_allocations to authenticated;

create policy inventory_batches_select_member
on public.inventory_batches for select to authenticated
using ((select private.is_active_business_member(business_id)));

create policy sale_batch_allocations_select_member
on public.sale_item_batch_allocations for select to authenticated
using ((select private.is_active_business_member(business_id)));

-- A private transaction marker is used instead of a client-settable custom
-- GUC to suppress automatic FIFO allocation while the batch-aware sale RPC
-- records its single product-level stock movement.
create table private.batch_allocation_context (
  backend_pid integer not null,
  transaction_id bigint not null,
  primary key (backend_pid, transaction_id)
);
revoke all on private.batch_allocation_context from public, anon, authenticated;

-- Batch tracking is opt-in for purchased finished goods and automatic for products
-- that already have a production setup. Ordinary materials retain moving-average costing.
alter table public.products add column batch_tracked boolean not null default false;
update public.products product
set batch_tracked = true
where exists (select 1 from public.recipes recipe
  where recipe.business_id = product.business_id and recipe.product_id = product.id);

-- New production setups automatically turn on batch costing for their output.
create or replace function private.enable_batch_tracking_for_production_output()
returns trigger
language plpgsql
security definer
set search_path = ''
as $basis$
begin
  update public.products
  set batch_tracked = true
  where id = new.product_id
    and business_id = new.business_id
    and not batch_tracked;
  return new;
end;
$basis$;

create trigger recipes_enable_output_batch_tracking
after insert or update of product_id on public.recipes
for each row execute function private.enable_batch_tracking_for_production_output();

create or replace function private.sync_product_batch_tracking()
returns trigger
language plpgsql
security definer
set search_path = ''
as $basis$
begin
  if tg_op = 'UPDATE' then
    if old.batch_tracked and not new.batch_tracked then
      if exists (select 1 from public.inventory_batches batch
        where batch.business_id = new.business_id and batch.product_id = new.id
          and batch.remaining_quantity > 0) then
        raise exception 'Batch tracking cannot be turned off while batch stock remains' using errcode = '23514';
      end if;
      if exists (select 1 from public.recipes recipe
        where recipe.business_id = new.business_id and recipe.product_id = new.id) then
        raise exception 'Batch tracking is required for products with a production setup' using errcode = '23514';
      end if;
      if exists (select 1 from public.sale_item_batch_allocations allocation
        where allocation.business_id = new.business_id and allocation.product_id = new.id) then
        raise exception 'Batch tracking cannot be turned off after batch-based sales have been recorded' using errcode = '23514';
      end if;
    end if;

    if new.batch_tracked and not old.batch_tracked and new.current_quantity > 0 then
      insert into public.inventory_batches (
        business_id, product_id, source_type, label, initial_quantity,
        remaining_quantity, unit_cost, cost_known
      ) values (
        new.business_id, new.id, 'opening', 'Opening stock', new.current_quantity,
        new.current_quantity,
        case when new.cost_source::text <> 'unknown' and new.cost_price is not null then new.cost_price else null end,
        new.cost_source::text <> 'unknown' and new.cost_price is not null
      );
    end if;
  elsif tg_op = 'INSERT' and new.batch_tracked and new.current_quantity > 0 then
    insert into public.inventory_batches (
      business_id, product_id, source_type, label, initial_quantity,
      remaining_quantity, unit_cost, cost_known
    ) values (
      new.business_id, new.id, 'opening', 'Opening stock', new.current_quantity,
      new.current_quantity,
      case when new.cost_source::text <> 'unknown' and new.cost_price is not null then new.cost_price else null end,
      new.cost_source::text <> 'unknown' and new.cost_price is not null
    );
  end if;
  return new;
end;
$basis$;

create trigger products_sync_batch_tracking
after insert or update of batch_tracked on public.products
for each row execute function private.sync_product_batch_tracking();

-- Purchasing normally copies the latest receipt cost onto the product.
-- For batch-tracked goods, the receipt trigger below creates a separate lot and
-- the remaining-lot replay derives the product's display average instead.
create or replace function private.mark_received_cost_known()
returns trigger
language plpgsql
security definer
set search_path = ''
as $basis$
begin
  update public.products
  set cost_price = new.base_unit_cost,
      cost_source = 'purchasing'
  where id = new.product_id
    and business_id = new.business_id
    and not batch_tracked;
  return new;
end;
$basis$;

-- Purchasing normally copies the latest receipt cost onto the product.
-- For batch-tracked goods, the receipt trigger below creates a separate lot and
-- the remaining-lot replay derives the product's display average instead.
create or replace function private.mark_received_cost_known()
returns trigger
language plpgsql
security definer
set search_path = ''
as $basis$
begin
  update public.products
  set cost_price = new.base_unit_cost,
      cost_source = 'purchasing'
  where id = new.product_id
    and business_id = new.business_id
    and not batch_tracked;
  return new;
end;
$basis$;

-- Batch-tracked cost is derived from the remaining lot values. Prevent direct
-- catalog edits from temporarily making the displayed average disagree with
-- those lot values; the trusted ledger replay sets this private marker.
create or replace function private.prevent_manual_batch_cost_override()
returns trigger
language plpgsql
security definer
set search_path = ''
as $basis$
begin
  if old.batch_tracked
    and (new.cost_price is distinct from old.cost_price
      or new.cost_source is distinct from old.cost_source)
    and coalesce(current_setting('basis.internal_cost_update', true), 'off') <> 'on'
  then
    raise exception 'Batch-tracked product cost is calculated from its stock batches'
      using errcode = '23514';
  end if;
  return new;
end;
$basis$;

create trigger products_prevent_batch_cost_override
before update of cost_price, cost_source on public.products
for each row execute function private.prevent_manual_batch_cost_override();

-- All stock already on hand becomes one opening lot. We do not pretend that
-- old sales can be mapped to individual production sessions.
insert into public.inventory_batches (
  business_id, product_id, source_type, label, initial_quantity,
  remaining_quantity, unit_cost, cost_known
)
select
  product.business_id,
  product.id,
  'opening',
  'Existing stock',
  product.current_quantity,
  product.current_quantity,
  case when product.cost_source::text <> 'unknown' and product.cost_price is not null then product.cost_price else null end,
  product.cost_source::text <> 'unknown' and product.cost_price is not null
from public.products product
where product.current_quantity > 0
  and product.batch_tracked
  and not exists (
    select 1
    from public.inventory_batches existing
    where existing.business_id = product.business_id
      and existing.product_id = product.id
      and existing.source_type = 'opening'
  );

create or replace function private.apply_inventory_batch_movement()
returns trigger
language plpgsql
security definer
set search_path = ''
as $basis$
declare
  v_product public.products%rowtype;
  v_batch record;
  v_left numeric(18,3);
  v_take numeric(18,3);
  v_unit_cost numeric(19,4);
  v_cost_known boolean;
  v_label text;
  v_source text;
  v_material_count bigint;
  v_costed_count bigint;
  v_material_cost numeric(19,4);
  v_expense_cost numeric(19,4);
  v_sale_item public.sale_items%rowtype;
  v_revenue numeric(19,4);
begin
  if exists (
    select 1 from private.batch_allocation_context context
    where context.backend_pid = pg_catalog.pg_backend_pid()
      and context.transaction_id = pg_catalog.txid_current()
  ) then
    return new;
  end if;

  select * into v_product
  from public.products
  where id = new.product_id and business_id = new.business_id;

  if not found then
    raise exception 'The inventory product for this movement was not found' using errcode = '23503';
  end if;
  if not v_product.batch_tracked then
    return new;
  end if;

  -- The weighted-average replay must not overwrite batch-specific valuation.
  -- It still runs for ordinary inventory products.
  if new.quantity > 0 then
    v_unit_cost := null;
    v_cost_known := false;
    v_source := new.source_type::text;
    v_label := case
      when v_source = 'production' then 'Production batch'
      when v_source = 'purchasing' then 'Purchase receipt'
      when v_source = 'manual' then 'Manual stock addition'
      else 'Stock addition'
    end;

    if v_source = 'production' and new.movement_type = 'stock_in' then
      select count(*), count(item.total_cost_snapshot),
        coalesce(sum(item.total_cost_snapshot), 0)::numeric(19,4)
      into v_material_count, v_costed_count, v_material_cost
      from public.production_batch_ingredients item
      where item.batch_id = new.source_reference
        and item.business_id = new.business_id;

      select coalesce(sum(expense.amount), 0)::numeric(19,4)
      into v_expense_cost
      from public.expenses expense
      where expense.production_batch_id = new.source_reference
        and expense.business_id = new.business_id
        and not expense.voided;

      if v_material_count > 0 and v_material_count = v_costed_count then
        v_unit_cost := round((v_material_cost + coalesce(v_expense_cost, 0)) / new.quantity, 4);
        v_cost_known := true;
      end if;
      select 'Production · ' || product.name into v_label
      from public.production_batches batch
      join public.recipes recipe on recipe.id = batch.recipe_id and recipe.business_id = batch.business_id
      join public.products product on product.id = recipe.product_id and product.business_id = recipe.business_id
      where batch.id = new.source_reference and batch.business_id = new.business_id;

    elsif v_source = 'purchasing' then
      select item.base_unit_cost into v_unit_cost
      from public.purchase_items item
      where item.purchase_id = new.source_reference
        and item.product_id = new.product_id
        and item.business_id = new.business_id
      limit 1;
      v_cost_known := v_unit_cost is not null;
      select 'Purchase · ' || coalesce(purchase.supplier_name, purchase.purchase_reference)
      into v_label
      from public.purchases purchase
      where purchase.id = new.source_reference and purchase.business_id = new.business_id;

    elsif v_product.cost_source::text <> 'unknown' then
      v_unit_cost := v_product.cost_price;
      v_cost_known := true;
    end if;

    insert into public.inventory_batches (
      business_id, product_id, source_type, source_reference, label,
      initial_quantity, remaining_quantity, unit_cost, cost_known, received_at
    ) values (
      new.business_id, new.product_id,
      case when v_source in ('production','purchasing','manual','system') then v_source else 'system' end,
      new.source_reference,
      coalesce(nullif(v_label, ''), v_product.name || ' stock'),
      new.quantity, new.quantity, v_unit_cost, v_cost_known, new.created_at
    )
    on conflict (business_id, product_id, source_type, source_reference)
      where source_reference is not null
    do nothing;

    return new;
  end if;

  if new.quantity >= 0 then
    return new;
  end if;

  v_left := abs(new.quantity);
  if new.source_type::text = 'sales' and new.source_reference is not null then
    select * into v_sale_item
    from public.sale_items
    where sale_id = new.source_reference
      and product_id = new.product_id
      and business_id = new.business_id;
    if not found then
      raise exception 'The sale item for this stock movement was not found' using errcode = '23503';
    end if;
  end if;

  for v_batch in
    select batch.*
    from public.inventory_batches batch
    where batch.business_id = new.business_id
      and batch.product_id = new.product_id
      and batch.remaining_quantity > 0
    order by batch.received_at, batch.id
    for update
  loop
    exit when v_left <= 0;
    v_take := least(v_left, v_batch.remaining_quantity);
    update public.inventory_batches
    set remaining_quantity = remaining_quantity - v_take
    where id = v_batch.id;

    if new.source_type::text = 'sales' and new.source_reference is not null then
      v_revenue := round(v_sale_item.line_total * v_take / nullif(v_sale_item.inventory_quantity, 0), 4);
      insert into public.sale_item_batch_allocations (
        business_id, sale_id, sale_item_id, product_id, batch_id, quantity,
        unit_cost_snapshot, total_cost_snapshot, revenue_snapshot, profit_snapshot
      ) values (
        new.business_id, new.source_reference, v_sale_item.id, new.product_id,
        v_batch.id, v_take, v_batch.unit_cost,
        case when v_batch.cost_known then round(v_take * v_batch.unit_cost, 4) else null end,
        v_revenue,
        case when v_batch.cost_known then round(v_revenue - (v_take * v_batch.unit_cost), 4) else null end
      );
    end if;

    v_left := v_left - v_take;
  end loop;

  if v_left > 0 then
    raise exception 'Not enough batch stock is available for this movement' using errcode = '23514';
  end if;

  if new.source_type::text = 'sales' and new.source_reference is not null then
    update public.sale_items item
    set estimated_unit_cost_basis = (
          select case when bool_and(allocation.unit_cost_snapshot is not null)
            then round(sum(allocation.total_cost_snapshot) / nullif(sum(allocation.quantity), 0), 4)
            else null end
          from public.sale_item_batch_allocations allocation
          where allocation.sale_item_id = item.id
        ),
        estimated_cost_source = case
          when exists (
            select 1 from public.sale_item_batch_allocations allocation
            where allocation.sale_item_id = item.id and allocation.unit_cost_snapshot is not null
          ) then 'weighted_average'::public.product_cost_source
          else null
        end
    where item.id = v_sale_item.id;
  end if;

  return new;
end;
$basis$;

create trigger inventory_movements_apply_batch_lots
after insert on public.inventory_movements
for each row execute function private.apply_inventory_batch_movement();

create or replace function public.get_product_inventory_batches(
  p_business_id uuid,
  p_product_id uuid
)
returns table (
  batch_id uuid,
  label text,
  source_type text,
  received_at timestamptz,
  initial_quantity numeric,
  remaining_quantity numeric,
  unit_cost numeric,
  cost_known boolean
)
language plpgsql
stable
security definer
set search_path = ''
as $basis$
begin
  if auth.uid() is null
    or private.active_business_role(p_business_id) not in ('owner','manager','employee','cashier')
    or not exists (
      select 1 from public.products product
      where product.id = p_product_id and product.business_id = p_business_id
    ) then
    raise exception 'Inventory access is required' using errcode = '42501';
  end if;

  if not exists (select 1 from public.products product
    where product.id = p_product_id and product.business_id = p_business_id and product.batch_tracked) then
    return;
  end if;

  return query
  select batch.id, batch.label, batch.source_type, batch.received_at,
    batch.initial_quantity, batch.remaining_quantity, batch.unit_cost, batch.cost_known
  from public.inventory_batches batch
  where batch.business_id = p_business_id
    and batch.product_id = p_product_id
    and batch.remaining_quantity > 0
  order by batch.received_at, batch.id;
end;
$basis$;

revoke all on function public.get_product_inventory_batches(uuid,uuid) from public, anon, authenticated;
grant execute on function public.get_product_inventory_batches(uuid,uuid) to authenticated;

-- Preserve the established record_sale API for ordinary products, but
-- prevent callers from bypassing explicit batch allocation for tracked goods.
alter function public.record_sale(jsonb,text,uuid,text,text)
  rename to record_sale_legacy;

create function public.record_sale(
  p_items jsonb,
  p_notes text default null,
  p_customer_id uuid default null,
  p_sales_channel text default 'walk_in',
  p_payment_method text default 'cash'
)
returns public.sales
language plpgsql
security definer
set search_path = ''
as $basis$
begin
  if p_items is null or jsonb_typeof(p_items) <> 'array' then
    return public.record_sale_legacy(p_items, p_notes, p_customer_id, p_sales_channel, p_payment_method);
  end if;

  if exists (
    select 1
    from jsonb_array_elements(p_items) item
    join public.products product
      on product.id = case
        when coalesce(item ->> 'product_id', '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}
    raise exception 'This sale contains batch-tracked products. Use the batch-aware sales operation.'
      using errcode = '22023';
  end if;
  return public.record_sale_legacy(p_items, p_notes, p_customer_id, p_sales_channel, p_payment_method);
end;
$basis$;

-- The existing transaction function remains responsible for customer, payment,
-- pricing, sale numbering and the single product-level stock deduction. This
-- wrapper adds the chosen lot allocation in the same database transaction.
create or replace function public.record_sale_with_batches(
  p_items jsonb,
  p_notes text default null,
  p_customer_id uuid default null,
  p_sales_channel text default 'walk_in',
  p_payment_method text default 'cash'
)
returns public.sales
language plpgsql
security definer
set search_path = ''
as $basis$
declare
  v_sale public.sales%rowtype;
  v_item jsonb;
  v_allocation jsonb;
  v_product_id uuid;
  v_is_batch_tracked boolean;
  v_sale_item public.sale_items%rowtype;
  v_batch public.inventory_batches%rowtype;
  v_expected numeric(18,3);
  v_allocated numeric(18,3);
  v_total_cost numeric(19,4);
  v_all_costed boolean;
  v_source_count integer;
begin
  if p_items is null or jsonb_typeof(p_items) <> 'array' then
    raise exception 'Sale items must be a JSON array' using errcode = '22023';
  end if;
  if exists (
    select 1 from jsonb_array_elements(p_items) item
    group by (item ->> 'product_id')::uuid having count(*) > 1
  ) then
    raise exception 'A product may appear only once in a sale' using errcode = '22023';
  end if;

  -- Suppress automatic FIFO allocation only inside this trusted transaction.
  -- The private marker cannot be set by an authenticated API client.
  insert into private.batch_allocation_context (backend_pid, transaction_id)
  values (pg_catalog.pg_backend_pid(), pg_catalog.txid_current());

  v_sale := public.record_sale_legacy(
    (select coalesce(jsonb_agg(item - 'batch_allocations'), '[]'::jsonb)
      from jsonb_array_elements(p_items) item),
    p_notes, p_customer_id, p_sales_channel, p_payment_method
  );

  delete from private.batch_allocation_context
  where backend_pid = pg_catalog.pg_backend_pid()
    and transaction_id = pg_catalog.txid_current();

  for v_item in select value from jsonb_array_elements(p_items)
  loop
    v_product_id := (v_item ->> 'product_id')::uuid;
    select product.batch_tracked into v_is_batch_tracked
    from public.products product
    where product.id = v_product_id and product.business_id = v_sale.business_id;

    if not coalesce(v_is_batch_tracked, false) then
      if v_item ? 'batch_allocations' and jsonb_typeof(v_item -> 'batch_allocations') = 'array'
        and jsonb_array_length(v_item -> 'batch_allocations') > 0 then
        raise exception 'This product is not tracked by batch' using errcode = '22023';
      end if;
      continue;
    end if;

    select * into v_sale_item
    from public.sale_items
    where sale_id = v_sale.id and product_id = v_product_id;

    if jsonb_typeof(v_item -> 'batch_allocations') <> 'array'
      or jsonb_array_length(v_item -> 'batch_allocations') < 1 then
      raise exception 'Choose at least one stock batch for each product' using errcode = '22023';
    end if;

    v_expected := v_sale_item.inventory_quantity;
    v_allocated := 0;
    v_total_cost := 0;
    v_all_costed := true;
    v_source_count := 0;

    if exists (
      select 1
      from jsonb_array_elements(v_item -> 'batch_allocations') allocation
      group by (allocation ->> 'batch_id')::uuid
      having count(*) > 1
    ) then
      raise exception 'A batch can only be selected once per sale item' using errcode = '22023';
    end if;

    for v_allocation in
      select value from jsonb_array_elements(v_item -> 'batch_allocations')
    loop
      if coalesce((v_allocation ->> 'quantity')::numeric, 0) <= 0
        or (v_allocation ->> 'quantity')::numeric <> round((v_allocation ->> 'quantity')::numeric, 3) then
        raise exception 'Batch quantities must be positive with up to three decimals' using errcode = '22023';
      end if;

      select * into v_batch
      from public.inventory_batches
      where id = (v_allocation ->> 'batch_id')::uuid
        and business_id = v_sale.business_id
        and product_id = v_product_id
      for update;

      if not found or v_batch.remaining_quantity < (v_allocation ->> 'quantity')::numeric then
        raise exception 'A selected batch no longer has enough stock. Review the batch quantities.' using errcode = '23514';
      end if;

      v_allocated := v_allocated + (v_allocation ->> 'quantity')::numeric;
      v_source_count := v_source_count + 1;
      if v_batch.cost_known then
        v_total_cost := v_total_cost + round(v_batch.unit_cost * (v_allocation ->> 'quantity')::numeric, 4);
      else
        v_all_costed := false;
      end if;

      insert into public.sale_item_batch_allocations (
        business_id, sale_id, sale_item_id, product_id, batch_id, quantity,
        unit_cost_snapshot, total_cost_snapshot, revenue_snapshot, profit_snapshot
      ) values (
        v_sale.business_id, v_sale.id, v_sale_item.id, v_product_id, v_batch.id,
        (v_allocation ->> 'quantity')::numeric(18,3),
        case when v_batch.cost_known then v_batch.unit_cost else null end,
        case when v_batch.cost_known then round(v_batch.unit_cost * (v_allocation ->> 'quantity')::numeric, 4) else null end,
        round(v_sale_item.line_total * (v_allocation ->> 'quantity')::numeric / nullif(v_expected, 0), 4),
        case when v_batch.cost_known then
          round(v_sale_item.line_total * (v_allocation ->> 'quantity')::numeric / nullif(v_expected, 0)
            - v_batch.unit_cost * (v_allocation ->> 'quantity')::numeric, 4)
          else null end
      );

      update public.inventory_batches
      set remaining_quantity = remaining_quantity - (v_allocation ->> 'quantity')::numeric
      where id = v_batch.id;
    end loop;

    if v_allocated <> v_expected then
      raise exception 'Batch quantities must add up to the inventory quantity being sold' using errcode = '22023';
    end if;

    update public.sale_items
    set estimated_unit_cost_basis = case when v_all_costed then round(v_total_cost / nullif(v_expected, 0), 4) else null end,
        estimated_cost_source = case when v_all_costed then 'weighted_average'::public.product_cost_source else null end
    where id = v_sale_item.id;

    -- Recalculate the product's displayed cost from the lots that remain after
    -- this explicit allocation (the legacy sale trigger ran before allocations).
    perform private.rebuild_product_weighted_average(v_product_id);
  end loop;

  return v_sale;
end;
$basis$;

-- All clients must use this boundary so batch-tracked products cannot be sold
-- without an explicit allocation. The function calls record_sale as its owner.
revoke all on function public.record_sale_legacy(jsonb,text,uuid,text,text) from public, anon, authenticated;
revoke all on function public.record_sale(jsonb,text,uuid,text,text) from public, anon, authenticated;
revoke all on function public.record_sale_with_batches(jsonb,text,uuid,text,text) from public, anon, authenticated;
grant execute on function public.record_sale(jsonb,text,uuid,text,text) to authenticated;
grant execute on function public.record_sale_with_batches(jsonb,text,uuid,text,text) to authenticated;

revoke all on function private.apply_inventory_batch_movement() from public, anon, authenticated;

-- For batch-tracked finished goods, the product-level cost is only a summary
-- of the remaining lots. Sales must remove the cost of the selected lot(s),
-- not the moving average of all lots. Raw materials keep the existing
-- moving-weighted-average ledger unchanged.
alter function private.rebuild_product_weighted_average(uuid)
  rename to rebuild_product_weighted_average_legacy;

create function private.rebuild_product_weighted_average(p_product_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $basis$
declare
  v_product public.products%rowtype;
  v_quantity numeric(18,3);
  v_value numeric(19,4);
  v_unknown_count bigint;
  v_previous_setting text := current_setting('basis.internal_cost_update', true);
begin
  select * into v_product
  from public.products
  where id = p_product_id
  for update;

  if not found then return; end if;

  if not v_product.batch_tracked then
    perform private.rebuild_product_weighted_average_legacy(p_product_id);
    return;
  end if;

  -- Linked production expenses can still be edited before the first sale.
  -- Refresh only unsold production lots; once a batch has supplied a sale,
  -- the existing production-cost lock protects its historical cost.
  update public.inventory_batches lot
  set unit_cost = case
        when costs.line_count > 0 and costs.line_count = costs.costed_count
          then round((costs.material_cost + costs.expense_cost) / lot.initial_quantity, 4)
        else null
      end,
      cost_known = (costs.line_count > 0 and costs.line_count = costs.costed_count)
  from (
    select batch.id,
      count(material.id) as line_count,
      count(material.total_cost_snapshot) as costed_count,
      coalesce(sum(material.total_cost_snapshot), 0)::numeric(19,4) as material_cost,
      coalesce((
        select sum(expense.amount)
        from public.expenses expense
        where expense.production_batch_id = batch.id
          and expense.business_id = batch.business_id
          and not expense.voided
      ), 0)::numeric(19,4) as expense_cost
    from public.inventory_batches batch
    left join public.production_batch_ingredients material
      on material.batch_id = batch.source_reference
     and material.business_id = batch.business_id
    where batch.business_id = v_product.business_id
      and batch.product_id = p_product_id
      and batch.source_type = 'production'
      and batch.source_reference is not null
      and not exists (
        select 1 from public.sale_item_batch_allocations allocation
        where allocation.batch_id = batch.id
      )
    group by batch.id
  ) costs
  where lot.id = costs.id;

  select coalesce(sum(lot.remaining_quantity), 0),
    coalesce(sum(lot.remaining_quantity * lot.unit_cost)
      filter (where lot.cost_known), 0)::numeric(19,4),
    count(*) filter (where lot.remaining_quantity > 0 and not lot.cost_known)
  into v_quantity, v_value, v_unknown_count
  from public.inventory_batches lot
  where lot.business_id = v_product.business_id
    and lot.product_id = p_product_id;

  if v_quantity <> v_product.current_quantity then
    raise exception 'Batch stock does not match the product quantity for product %', p_product_id
      using errcode = '23514';
  end if;

  perform set_config('basis.internal_cost_update', 'on', true);
  if v_quantity > 0 and v_unknown_count = 0 then
    update public.products
    set cost_price = round(v_value / v_quantity, 4),
        cost_source = 'weighted_average'
    where id = p_product_id;
  elsif v_quantity > 0 then
    update public.products
    set cost_source = 'unknown'
    where id = p_product_id;
  else
    update public.products
    set cost_source = 'unknown'
    where id = p_product_id;
  end if;
  perform set_config('basis.internal_cost_update', coalesce(v_previous_setting, 'off'), true);
exception when others then
  perform set_config('basis.internal_cost_update', coalesce(v_previous_setting, 'off'), true);
  raise;
end;
$basis$;

revoke all on function private.rebuild_product_weighted_average(uuid) from public, anon, authenticated;

-- A production expense is locked only after stock from that exact production
-- batch has been sold. Sales from older or newer batches must not lock it.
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
begin
  if tg_op = 'INSERT' then
    v_batch_ids := array[new.production_batch_id];
  elsif tg_op = 'DELETE' then
    v_batch_ids := array[old.production_batch_id];
  else
    v_batch_ids := array[old.production_batch_id, new.production_batch_id];
  end if;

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
    select distinct ids.batch_id
    from unnest(array_remove(v_batch_ids, null)) as ids(batch_id)
  loop
    if exists (
      select 1
      from public.inventory_batches lot
      join public.sale_item_batch_allocations allocation
        on allocation.batch_id = lot.id
       and allocation.business_id = lot.business_id
      where lot.source_type = 'production'
        and lot.source_reference = v_batch_id
    ) then
      raise exception 'Production costs cannot be changed after stock from this batch has been sold'
        using errcode = '23514';
    end if;
  end loop;

  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$basis$;

-- The existing movement trigger replays the product cost immediately after a
-- stock movement. During the batch-aware sale wrapper the selected lots have
-- not been deducted yet, so defer this replay until explicit allocations finish.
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
  if exists (
    select 1
    from private.batch_allocation_context context
    join public.products product
      on product.id = new.product_id and product.batch_tracked
    where context.backend_pid = pg_catalog.pg_backend_pid()
      and context.transaction_id = pg_catalog.txid_current()
  ) then
    return new;
  end if;

  perform private.rebuild_product_weighted_average(new.product_id);

  if new.source_type::text = 'sales' and new.source_reference is not null then
    select movement.unit_cost_snapshot, movement.cost_source_snapshot
      into v_unit_cost, v_cost_source
    from public.inventory_movements movement
    where movement.id = new.id;

    update public.sale_items
    set estimated_unit_cost_basis = v_unit_cost,
        estimated_cost_source = case when v_unit_cost is null then null else v_cost_source end
    where sale_id = new.source_reference
      and product_id = new.product_id
      and business_id = new.business_id;
  end if;
  return new;
end;
$basis$;

revoke all on function private.rebuild_product_weighted_average_after_movement() from public, anon, authenticated;

comment on table public.inventory_batches is
  'Remaining stock lots with independent, immutable unit-cost snapshots for batch-aware inventory.';
comment on table public.sale_item_batch_allocations is
  'Immutable sale-to-lot allocations with batch-specific cost, revenue and profit snapshots.';
comment on function public.record_sale_with_batches(jsonb,text,uuid,text,text) is
  'Atomically records mixed tracked and untracked products. Batch-tracked products require explicit allocations; ordinary products keep weighted-average costing.';

          then (item ->> 'product_id')::uuid
        else null
      end
    where product.batch_tracked
  ) then
    raise exception 'This sale contains batch-tracked products. Use the batch-aware sales operation.'
      using errcode = '22023';
  end if;
  return public.record_sale_legacy(p_items, p_notes, p_customer_id, p_sales_channel, p_payment_method);
end;
$basis$;

-- The existing transaction function remains responsible for customer, payment,
-- pricing, sale numbering and the single product-level stock deduction. This
-- wrapper adds the chosen lot allocation in the same database transaction.
create or replace function public.record_sale_with_batches(
  p_items jsonb,
  p_notes text default null,
  p_customer_id uuid default null,
  p_sales_channel text default 'walk_in',
  p_payment_method text default 'cash'
)
returns public.sales
language plpgsql
security definer
set search_path = ''
as $basis$
declare
  v_sale public.sales%rowtype;
  v_item jsonb;
  v_allocation jsonb;
  v_product_id uuid;
  v_is_batch_tracked boolean;
  v_sale_item public.sale_items%rowtype;
  v_batch public.inventory_batches%rowtype;
  v_expected numeric(18,3);
  v_allocated numeric(18,3);
  v_total_cost numeric(19,4);
  v_all_costed boolean;
  v_source_count integer;
begin
  if p_items is null or jsonb_typeof(p_items) <> 'array' then
    raise exception 'Sale items must be a JSON array' using errcode = '22023';
  end if;
  if exists (
    select 1 from jsonb_array_elements(p_items) item
    group by (item ->> 'product_id')::uuid having count(*) > 1
  ) then
    raise exception 'A product may appear only once in a sale' using errcode = '22023';
  end if;

  -- Suppress automatic FIFO allocation only inside this trusted transaction.
  -- The private marker cannot be set by an authenticated API client.
  insert into private.batch_allocation_context (backend_pid, transaction_id)
  values (pg_catalog.pg_backend_pid(), pg_catalog.txid_current());

  v_sale := public.record_sale_legacy(
    (select coalesce(jsonb_agg(item - 'batch_allocations'), '[]'::jsonb)
      from jsonb_array_elements(p_items) item),
    p_notes, p_customer_id, p_sales_channel, p_payment_method
  );

  delete from private.batch_allocation_context
  where backend_pid = pg_catalog.pg_backend_pid()
    and transaction_id = pg_catalog.txid_current();

  for v_item in select value from jsonb_array_elements(p_items)
  loop
    v_product_id := (v_item ->> 'product_id')::uuid;
    select product.batch_tracked into v_is_batch_tracked
    from public.products product
    where product.id = v_product_id and product.business_id = v_sale.business_id;

    if not coalesce(v_is_batch_tracked, false) then
      if v_item ? 'batch_allocations' and jsonb_typeof(v_item -> 'batch_allocations') = 'array'
        and jsonb_array_length(v_item -> 'batch_allocations') > 0 then
        raise exception 'This product is not tracked by batch' using errcode = '22023';
      end if;
      continue;
    end if;

    select * into v_sale_item
    from public.sale_items
    where sale_id = v_sale.id and product_id = v_product_id;

    if jsonb_typeof(v_item -> 'batch_allocations') <> 'array'
      or jsonb_array_length(v_item -> 'batch_allocations') < 1 then
      raise exception 'Choose at least one stock batch for each product' using errcode = '22023';
    end if;

    v_expected := v_sale_item.inventory_quantity;
    v_allocated := 0;
    v_total_cost := 0;
    v_all_costed := true;
    v_source_count := 0;

    if exists (
      select 1
      from jsonb_array_elements(v_item -> 'batch_allocations') allocation
      group by (allocation ->> 'batch_id')::uuid
      having count(*) > 1
    ) then
      raise exception 'A batch can only be selected once per sale item' using errcode = '22023';
    end if;

    for v_allocation in
      select value from jsonb_array_elements(v_item -> 'batch_allocations')
    loop
      if coalesce((v_allocation ->> 'quantity')::numeric, 0) <= 0
        or (v_allocation ->> 'quantity')::numeric <> round((v_allocation ->> 'quantity')::numeric, 3) then
        raise exception 'Batch quantities must be positive with up to three decimals' using errcode = '22023';
      end if;

      select * into v_batch
      from public.inventory_batches
      where id = (v_allocation ->> 'batch_id')::uuid
        and business_id = v_sale.business_id
        and product_id = v_product_id
      for update;

      if not found or v_batch.remaining_quantity < (v_allocation ->> 'quantity')::numeric then
        raise exception 'A selected batch no longer has enough stock. Review the batch quantities.' using errcode = '23514';
      end if;

      v_allocated := v_allocated + (v_allocation ->> 'quantity')::numeric;
      v_source_count := v_source_count + 1;
      if v_batch.cost_known then
        v_total_cost := v_total_cost + round(v_batch.unit_cost * (v_allocation ->> 'quantity')::numeric, 4);
      else
        v_all_costed := false;
      end if;

      insert into public.sale_item_batch_allocations (
        business_id, sale_id, sale_item_id, product_id, batch_id, quantity,
        unit_cost_snapshot, total_cost_snapshot, revenue_snapshot, profit_snapshot
      ) values (
        v_sale.business_id, v_sale.id, v_sale_item.id, v_product_id, v_batch.id,
        (v_allocation ->> 'quantity')::numeric(18,3),
        case when v_batch.cost_known then v_batch.unit_cost else null end,
        case when v_batch.cost_known then round(v_batch.unit_cost * (v_allocation ->> 'quantity')::numeric, 4) else null end,
        round(v_sale_item.line_total * (v_allocation ->> 'quantity')::numeric / nullif(v_expected, 0), 4),
        case when v_batch.cost_known then
          round(v_sale_item.line_total * (v_allocation ->> 'quantity')::numeric / nullif(v_expected, 0)
            - v_batch.unit_cost * (v_allocation ->> 'quantity')::numeric, 4)
          else null end
      );

      update public.inventory_batches
      set remaining_quantity = remaining_quantity - (v_allocation ->> 'quantity')::numeric
      where id = v_batch.id;
    end loop;

    if v_allocated <> v_expected then
      raise exception 'Batch quantities must add up to the inventory quantity being sold' using errcode = '22023';
    end if;

    update public.sale_items
    set estimated_unit_cost_basis = case when v_all_costed then round(v_total_cost / nullif(v_expected, 0), 4) else null end,
        estimated_cost_source = case when v_all_costed then 'weighted_average'::public.product_cost_source else null end
    where id = v_sale_item.id;

    -- Recalculate the product's displayed cost from the lots that remain after
    -- this explicit allocation (the legacy sale trigger ran before allocations).
    perform private.rebuild_product_weighted_average(v_product_id);
  end loop;

  return v_sale;
end;
$basis$;

-- All clients must use this boundary so batch-tracked products cannot be sold
-- without an explicit allocation. The function calls record_sale as its owner.
revoke all on function public.record_sale_legacy(jsonb,text,uuid,text,text) from public, anon, authenticated;
revoke all on function public.record_sale(jsonb,text,uuid,text,text) from public, anon, authenticated;
revoke all on function public.record_sale_with_batches(jsonb,text,uuid,text,text) from public, anon, authenticated;
grant execute on function public.record_sale(jsonb,text,uuid,text,text) to authenticated;
grant execute on function public.record_sale_with_batches(jsonb,text,uuid,text,text) to authenticated;

revoke all on function private.apply_inventory_batch_movement() from public, anon, authenticated;

-- For batch-tracked finished goods, the product-level cost is only a summary
-- of the remaining lots. Sales must remove the cost of the selected lot(s),
-- not the moving average of all lots. Raw materials keep the existing
-- moving-weighted-average ledger unchanged.
alter function private.rebuild_product_weighted_average(uuid)
  rename to rebuild_product_weighted_average_legacy;

create function private.rebuild_product_weighted_average(p_product_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $basis$
declare
  v_product public.products%rowtype;
  v_quantity numeric(18,3);
  v_value numeric(19,4);
  v_unknown_count bigint;
  v_previous_setting text := current_setting('basis.internal_cost_update', true);
begin
  select * into v_product
  from public.products
  where id = p_product_id
  for update;

  if not found then return; end if;

  if not v_product.batch_tracked then
    perform private.rebuild_product_weighted_average_legacy(p_product_id);
    return;
  end if;

  -- Linked production expenses can still be edited before the first sale.
  -- Refresh only unsold production lots; once a batch has supplied a sale,
  -- the existing production-cost lock protects its historical cost.
  update public.inventory_batches lot
  set unit_cost = case
        when costs.line_count > 0 and costs.line_count = costs.costed_count
          then round((costs.material_cost + costs.expense_cost) / lot.initial_quantity, 4)
        else null
      end,
      cost_known = (costs.line_count > 0 and costs.line_count = costs.costed_count)
  from (
    select batch.id,
      count(material.id) as line_count,
      count(material.total_cost_snapshot) as costed_count,
      coalesce(sum(material.total_cost_snapshot), 0)::numeric(19,4) as material_cost,
      coalesce((
        select sum(expense.amount)
        from public.expenses expense
        where expense.production_batch_id = batch.id
          and expense.business_id = batch.business_id
          and not expense.voided
      ), 0)::numeric(19,4) as expense_cost
    from public.inventory_batches batch
    left join public.production_batch_ingredients material
      on material.batch_id = batch.source_reference
     and material.business_id = batch.business_id
    where batch.business_id = v_product.business_id
      and batch.product_id = p_product_id
      and batch.source_type = 'production'
      and batch.source_reference is not null
      and not exists (
        select 1 from public.sale_item_batch_allocations allocation
        where allocation.batch_id = batch.id
      )
    group by batch.id
  ) costs
  where lot.id = costs.id;

  select coalesce(sum(lot.remaining_quantity), 0),
    coalesce(sum(lot.remaining_quantity * lot.unit_cost)
      filter (where lot.cost_known), 0)::numeric(19,4),
    count(*) filter (where lot.remaining_quantity > 0 and not lot.cost_known)
  into v_quantity, v_value, v_unknown_count
  from public.inventory_batches lot
  where lot.business_id = v_product.business_id
    and lot.product_id = p_product_id;

  if v_quantity <> v_product.current_quantity then
    raise exception 'Batch stock does not match the product quantity for product %', p_product_id
      using errcode = '23514';
  end if;

  perform set_config('basis.internal_cost_update', 'on', true);
  if v_quantity > 0 and v_unknown_count = 0 then
    update public.products
    set cost_price = round(v_value / v_quantity, 4),
        cost_source = 'weighted_average'
    where id = p_product_id;
  elsif v_quantity > 0 then
    update public.products
    set cost_source = 'unknown'
    where id = p_product_id;
  else
    update public.products
    set cost_source = 'unknown'
    where id = p_product_id;
  end if;
  perform set_config('basis.internal_cost_update', coalesce(v_previous_setting, 'off'), true);
exception when others then
  perform set_config('basis.internal_cost_update', coalesce(v_previous_setting, 'off'), true);
  raise;
end;
$basis$;

revoke all on function private.rebuild_product_weighted_average(uuid) from public, anon, authenticated;

-- A production expense is locked only after stock from that exact production
-- batch has been sold. Sales from older or newer batches must not lock it.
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
begin
  if tg_op = 'INSERT' then
    v_batch_ids := array[new.production_batch_id];
  elsif tg_op = 'DELETE' then
    v_batch_ids := array[old.production_batch_id];
  else
    v_batch_ids := array[old.production_batch_id, new.production_batch_id];
  end if;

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
    select distinct ids.batch_id
    from unnest(array_remove(v_batch_ids, null)) as ids(batch_id)
  loop
    if exists (
      select 1
      from public.inventory_batches lot
      join public.sale_item_batch_allocations allocation
        on allocation.batch_id = lot.id
       and allocation.business_id = lot.business_id
      where lot.source_type = 'production'
        and lot.source_reference = v_batch_id
    ) then
      raise exception 'Production costs cannot be changed after stock from this batch has been sold'
        using errcode = '23514';
    end if;
  end loop;

  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$basis$;

-- The existing movement trigger replays the product cost immediately after a
-- stock movement. During the batch-aware sale wrapper the selected lots have
-- not been deducted yet, so defer this replay until explicit allocations finish.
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
  if exists (
    select 1
    from private.batch_allocation_context context
    join public.products product
      on product.id = new.product_id and product.batch_tracked
    where context.backend_pid = pg_catalog.pg_backend_pid()
      and context.transaction_id = pg_catalog.txid_current()
  ) then
    return new;
  end if;

  perform private.rebuild_product_weighted_average(new.product_id);

  if new.source_type::text = 'sales' and new.source_reference is not null then
    select movement.unit_cost_snapshot, movement.cost_source_snapshot
      into v_unit_cost, v_cost_source
    from public.inventory_movements movement
    where movement.id = new.id;

    update public.sale_items
    set estimated_unit_cost_basis = v_unit_cost,
        estimated_cost_source = case when v_unit_cost is null then null else v_cost_source end
    where sale_id = new.source_reference
      and product_id = new.product_id
      and business_id = new.business_id;
  end if;
  return new;
end;
$basis$;

revoke all on function private.rebuild_product_weighted_average_after_movement() from public, anon, authenticated;

comment on table public.inventory_batches is
  'Remaining stock lots with independent, immutable unit-cost snapshots for batch-aware inventory.';
comment on table public.sale_item_batch_allocations is
  'Immutable sale-to-lot allocations with batch-specific cost, revenue and profit snapshots.';
comment on function public.record_sale_with_batches(jsonb,text,uuid,text,text) is
  'Atomically records mixed tracked and untracked products. Batch-tracked products require explicit allocations; ordinary products keep weighted-average costing.';
