-- Inventory write-offs with explicit batch allocation and immutable loss-cost snapshots.
-- The composite key supports tenant-safe foreign keys from write-off records.
create unique index if not exists inventory_movements_business_id_id_key
  on public.inventory_movements(business_id,id);

create table public.inventory_write_offs (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null,
  product_id uuid not null,
  movement_id uuid not null,
  request_id uuid not null,
  quantity numeric(18,3) not null check (quantity > 0),
  reason text not null check (reason in ('expired','spoiled','damaged','lost','other')),
  notes text check (notes is null or length(btrim(notes)) between 1 and 1000),
  total_cost numeric(19,4),
  cost_known boolean not null,
  created_by uuid not null references public.profiles(id) on delete restrict,
  created_at timestamptz not null default now(),
  constraint inventory_write_offs_cost_check check (
    (cost_known and total_cost is not null and total_cost >= 0)
    or (not cost_known and total_cost is null)
  ),
  constraint inventory_write_offs_business_id_key unique (business_id,id),
  constraint inventory_write_offs_request_key unique (business_id,request_id),
  constraint inventory_write_offs_movement_fk foreign key (business_id,movement_id)
    references public.inventory_movements(business_id,id) on delete restrict,
  constraint inventory_write_offs_product_fk foreign key (business_id,product_id)
    references public.products(business_id,id) on delete restrict
);

create table public.inventory_write_off_allocations (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null,
  write_off_id uuid not null,
  product_id uuid not null,
  batch_id uuid,
  quantity numeric(18,3) not null check (quantity > 0),
  unit_cost_snapshot numeric(19,4),
  total_cost_snapshot numeric(19,4),
  cost_known boolean not null,
  created_at timestamptz not null default now(),
  constraint inventory_write_off_allocations_cost_check check (
    (cost_known and unit_cost_snapshot is not null and total_cost_snapshot is not null
      and unit_cost_snapshot >= 0 and total_cost_snapshot >= 0)
    or (not cost_known and unit_cost_snapshot is null and total_cost_snapshot is null)
  ),
  constraint inventory_write_off_allocations_write_off_fk foreign key (business_id,write_off_id)
    references public.inventory_write_offs(business_id,id) on delete restrict,
  constraint inventory_write_off_allocations_product_fk foreign key (business_id,product_id)
    references public.products(business_id,id) on delete restrict,
  constraint inventory_write_off_allocations_batch_fk foreign key (business_id,batch_id)
    references public.inventory_batches(business_id,id) on delete restrict
);

create unique index inventory_write_off_allocations_batch_unique_idx
  on public.inventory_write_off_allocations(write_off_id,batch_id)
  where batch_id is not null;
create index inventory_write_offs_business_created_idx
  on public.inventory_write_offs(business_id,created_at desc);

alter table public.inventory_write_offs enable row level security;
alter table public.inventory_write_off_allocations enable row level security;
revoke all on public.inventory_write_offs, public.inventory_write_off_allocations from public,anon,authenticated;
grant select on public.inventory_write_offs, public.inventory_write_off_allocations to authenticated;

create policy inventory_write_offs_select_member
on public.inventory_write_offs for select to authenticated
using ((select private.is_active_business_member(business_id)));
create policy inventory_write_off_allocations_select_member
on public.inventory_write_off_allocations for select to authenticated
using ((select private.is_active_business_member(business_id)));

create function public.record_inventory_write_off(
  p_product_id uuid,
  p_quantity numeric,
  p_reason text,
  p_notes text default null,
  p_batch_allocations jsonb default '[]'::jsonb,
  p_request_id uuid default null
)
returns public.inventory_write_offs
language plpgsql
security definer
set search_path = ''
as $basis$
declare
  v_actor uuid := auth.uid();
  v_role public.business_role;
  v_product public.products%rowtype;
  v_batch public.inventory_batches%rowtype;
  v_allocation jsonb;
  v_allocated numeric(18,3) := 0;
  v_cost numeric(19,4) := 0;
  v_cost_known boolean := true;
  v_unit_cost numeric(19,4);
  v_write_off public.inventory_write_offs%rowtype;
  v_movement public.inventory_movements%rowtype;
  v_movement_type public.inventory_movement_type;
  v_reason_label text;
begin
  if v_actor is null or coalesce(auth.role(),'') <> 'authenticated' then
    raise exception 'Authentication is required' using errcode = '42501';
  end if;
  if p_request_id is null then
    raise exception 'A write-off request identifier is required' using errcode = '22023';
  end if;
  if p_quantity is null or p_quantity <= 0 or p_quantity <> round(p_quantity,3)
    or p_quantity > 999999999999999.999 then
    raise exception 'Write-off quantity must be positive with up to three decimals' using errcode = '22023';
  end if;
  if p_reason is null or p_reason not in ('expired','spoiled','damaged','lost','other') then
    raise exception 'Choose a valid write-off reason' using errcode = '22023';
  end if;
  if p_notes is not null and length(btrim(p_notes)) > 1000 then
    raise exception 'Notes must be 1,000 characters or fewer' using errcode = '22023';
  end if;
  if jsonb_typeof(coalesce(p_batch_allocations,'[]'::jsonb)) <> 'array' then
    raise exception 'Batch allocations must be a list' using errcode = '22023';
  end if;

  select * into v_product
  from public.products
  where id = p_product_id
  for update;
  if not found then
    raise exception 'Product was not found' using errcode = '42501';
  end if;

  v_role := private.active_business_role(v_product.business_id);
  if coalesce(v_role::text,'') not in ('owner','manager','employee') then
    raise exception 'Inventory write-off access is required' using errcode = '42501';
  end if;

  select * into v_write_off
  from public.inventory_write_offs
  where business_id = v_product.business_id and request_id = p_request_id;
  if found then return v_write_off; end if;

  if p_quantity > v_product.current_quantity then
    raise exception 'There is not enough stock for this write-off' using errcode = '23514';
  end if;

  if v_product.batch_tracked then
    if jsonb_array_length(coalesce(p_batch_allocations,'[]'::jsonb)) = 0 then
      raise exception 'Select the batch or batches being written off' using errcode = '22023';
    end if;
    if exists (
      select 1 from jsonb_array_elements(p_batch_allocations) item
      group by (item ->> 'batch_id')::uuid having count(*) > 1
    ) then
      raise exception 'A batch can only be selected once' using errcode = '22023';
    end if;

    for v_allocation in select value from jsonb_array_elements(p_batch_allocations)
    loop
      if nullif(v_allocation ->> 'batch_id','') is null
        or coalesce((v_allocation ->> 'quantity')::numeric,0) <= 0
        or (v_allocation ->> 'quantity')::numeric <> round((v_allocation ->> 'quantity')::numeric,3) then
        raise exception 'Each selected batch needs a positive quantity with up to three decimals' using errcode = '22023';
      end if;
      select * into v_batch
      from public.inventory_batches
      where id = (v_allocation ->> 'batch_id')::uuid
        and business_id = v_product.business_id and product_id = v_product.id
      for update;
      if not found or v_batch.remaining_quantity < (v_allocation ->> 'quantity')::numeric then
        raise exception 'A selected batch does not have enough stock. Refresh and review the quantities.' using errcode = '23514';
      end if;
      v_allocated := v_allocated + (v_allocation ->> 'quantity')::numeric;
      if v_batch.cost_known then
        v_cost := v_cost + round(v_batch.unit_cost * (v_allocation ->> 'quantity')::numeric,4);
      else
        v_cost_known := false;
      end if;
    end loop;
    if v_allocated <> p_quantity then
      raise exception 'The quantities selected from batches must add up to the write-off quantity' using errcode = '22023';
    end if;
  else
    if jsonb_array_length(coalesce(p_batch_allocations,'[]'::jsonb)) <> 0 then
      raise exception 'This product is not batch-tracked' using errcode = '22023';
    end if;
    if v_product.cost_source::text = 'unknown' then
      v_cost_known := false;
    else
      v_unit_cost := v_product.cost_price;
      v_cost := round(v_unit_cost * p_quantity,4);
    end if;
  end if;

  v_reason_label := case p_reason
    when 'expired' then 'Expired'
    when 'spoiled' then 'Spoiled'
    when 'damaged' then 'Damaged'
    when 'lost' then 'Lost / missing'
    else 'Other'
  end;
  v_movement_type := case when p_reason = 'lost' then 'lost'::public.inventory_movement_type
    else 'damaged'::public.inventory_movement_type end;

  if v_product.batch_tracked then
    -- Deduct the explicitly selected lots before the movement trigger replays
    -- batch valuation; the private context prevents automatic FIFO allocation.
    for v_allocation in select value from jsonb_array_elements(p_batch_allocations)
    loop
      select * into v_batch from public.inventory_batches
      where id = (v_allocation ->> 'batch_id')::uuid
        and business_id = v_product.business_id and product_id = v_product.id
      for update;
      update public.inventory_batches
      set remaining_quantity = remaining_quantity - (v_allocation ->> 'quantity')::numeric
      where id = v_batch.id;
    end loop;
    insert into private.batch_allocation_context(backend_pid,transaction_id)
    values (pg_catalog.pg_backend_pid(),pg_catalog.txid_current())
    on conflict do nothing;
  end if;

  v_movement := public.record_inventory_movement(
    v_product.id,v_movement_type,p_quantity,
    'Write-off · ' || v_reason_label,
    'manual',null
  );

  if v_product.batch_tracked then
    delete from private.batch_allocation_context
    where backend_pid = pg_catalog.pg_backend_pid() and transaction_id = pg_catalog.txid_current();
  end if;

  insert into public.inventory_write_offs (
    business_id,product_id,movement_id,request_id,quantity,reason,notes,total_cost,cost_known,created_by
  ) values (
    v_product.business_id,v_product.id,v_movement.id,
    p_request_id,p_quantity,p_reason,nullif(btrim(p_notes),''),
    case when v_cost_known then v_cost else null end,v_cost_known,v_actor
  ) returning * into v_write_off;

  if v_product.batch_tracked then
    for v_allocation in select value from jsonb_array_elements(p_batch_allocations)
    loop
      select * into v_batch from public.inventory_batches
      where id = (v_allocation ->> 'batch_id')::uuid
        and business_id = v_product.business_id and product_id = v_product.id;
      insert into public.inventory_write_off_allocations (
        business_id,write_off_id,product_id,batch_id,quantity,unit_cost_snapshot,total_cost_snapshot,cost_known
      ) values (
        v_product.business_id,v_write_off.id,v_product.id,v_batch.id,
        (v_allocation ->> 'quantity')::numeric,
        case when v_batch.cost_known then v_batch.unit_cost else null end,
        case when v_batch.cost_known then round(v_batch.unit_cost * (v_allocation ->> 'quantity')::numeric,4) else null end,
        v_batch.cost_known
      );
    end loop;
  else
    insert into public.inventory_write_off_allocations (
      business_id,write_off_id,product_id,batch_id,quantity,unit_cost_snapshot,total_cost_snapshot,cost_known
    ) values (
      v_product.business_id,v_write_off.id,v_product.id,null,p_quantity,
      case when v_cost_known then v_unit_cost else null end,
      case when v_cost_known then v_cost else null end,v_cost_known
    );
  end if;

  if v_product.batch_tracked then
    perform private.rebuild_product_weighted_average(v_product.id);
  end if;

  return v_write_off;
end;
$basis$;

revoke all on function public.record_inventory_write_off(uuid,numeric,text,text,jsonb,uuid) from public,anon,authenticated;
grant execute on function public.record_inventory_write_off(uuid,numeric,text,text,jsonb,uuid) to authenticated;

comment on function public.record_inventory_write_off(uuid,numeric,text,text,jsonb,uuid) is
  'Atomically removes written-off stock, requires explicit batch allocations for tracked products, and snapshots the inventory loss cost.';


-- Preserve production batch cost snapshots once any stock from the batch has
-- been sold or written off. Later edits to linked expenses must not rewrite
-- the unit cost underlying a historical sale or inventory loss.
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
    ) or exists (
      select 1
      from public.inventory_batches lot
      join public.inventory_write_off_allocations allocation
        on allocation.batch_id = lot.id
       and allocation.business_id = lot.business_id
      where lot.source_type = 'production'
        and lot.source_reference = v_batch_id
    ) then
      raise exception 'Production costs cannot be changed after stock from this batch has been sold or written off'
        using errcode = '23514';
    end if;
  end loop;

  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$basis$;

revoke all on function private.prevent_late_production_cost_changes() from public, anon, authenticated;
