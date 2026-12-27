-- Promotional giveaways: explicit stock removal, batch cost snapshots and linked expense.
create table public.inventory_giveaways (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null,
  product_id uuid not null,
  movement_id uuid not null,
  request_id uuid not null,
  quantity numeric(18,3) not null check (quantity > 0),
  recipient text check (recipient is null or length(btrim(recipient)) between 1 and 200),
  reason text check (reason is null or length(btrim(reason)) between 1 and 1000),
  total_cost numeric(19,4),
  cost_known boolean not null,
  expense_id uuid,
  created_by uuid not null references public.profiles(id) on delete restrict,
  created_at timestamptz not null default now(),
  constraint inventory_giveaways_cost_check check (
    (cost_known and total_cost is not null and total_cost >= 0)
    or (not cost_known and total_cost is null)
  ),
  constraint inventory_giveaways_business_id_key unique (business_id,id),
  constraint inventory_giveaways_request_key unique (business_id,request_id),
  constraint inventory_giveaways_movement_fk foreign key (business_id,movement_id)
    references public.inventory_movements(business_id,id) on delete restrict,
  constraint inventory_giveaways_product_fk foreign key (business_id,product_id)
    references public.products(business_id,id) on delete restrict,
  constraint inventory_giveaways_expense_fk foreign key (business_id,expense_id)
    references public.expenses(business_id,id) on delete restrict
);

create table public.inventory_giveaway_allocations (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null,
  giveaway_id uuid not null,
  product_id uuid not null,
  batch_id uuid,
  quantity numeric(18,3) not null check (quantity > 0),
  unit_cost_snapshot numeric(19,4),
  total_cost_snapshot numeric(19,4),
  cost_known boolean not null,
  created_at timestamptz not null default now(),
  constraint inventory_giveaway_allocations_cost_check check (
    (cost_known and unit_cost_snapshot is not null and total_cost_snapshot is not null
      and unit_cost_snapshot >= 0 and total_cost_snapshot >= 0)
    or (not cost_known and unit_cost_snapshot is null and total_cost_snapshot is null)
  ),
  constraint inventory_giveaway_allocations_giveaway_fk foreign key (business_id,giveaway_id)
    references public.inventory_giveaways(business_id,id) on delete restrict,
  constraint inventory_giveaway_allocations_product_fk foreign key (business_id,product_id)
    references public.products(business_id,id) on delete restrict,
  constraint inventory_giveaway_allocations_batch_fk foreign key (business_id,batch_id)
    references public.inventory_batches(business_id,id) on delete restrict
);

create unique index inventory_giveaway_allocations_batch_unique_idx
  on public.inventory_giveaway_allocations(giveaway_id,batch_id)
  where batch_id is not null;
create index inventory_giveaways_business_created_idx
  on public.inventory_giveaways(business_id,created_at desc);

alter table public.inventory_giveaways enable row level security;
alter table public.inventory_giveaway_allocations enable row level security;
revoke all on public.inventory_giveaways,public.inventory_giveaway_allocations from public,anon,authenticated;
grant select on public.inventory_giveaways,public.inventory_giveaway_allocations to authenticated;

create policy inventory_giveaways_select_member
on public.inventory_giveaways for select to authenticated
using (coalesce((select private.active_business_role(business_id)::text), '') in ('owner','manager'));
create policy inventory_giveaway_allocations_select_member
on public.inventory_giveaway_allocations for select to authenticated
using ((select private.is_active_business_member(business_id)));

-- A dedicated system category makes giveaway cost visible in Finance as
-- promotional expense without requiring the optional Expenses module UI.
insert into public.expense_categories(business_id,name,is_system)
select id,'Promotional Giveaways',true from public.businesses
on conflict (business_id,(lower(name))) do nothing;

create function public.record_inventory_giveaway(
  p_product_id uuid,
  p_quantity numeric,
  p_recipient text default null,
  p_reason text default null,
  p_batch_allocations jsonb default '[]'::jsonb,
  p_request_id uuid default null
)
returns public.inventory_giveaways
language plpgsql
security definer
set search_path = ''
as $basis$
declare
  v_actor uuid := auth.uid();
  v_product public.products%rowtype;
  v_batch public.inventory_batches%rowtype;
  v_allocation jsonb;
  v_allocated numeric(18,3) := 0;
  v_cost numeric(19,4) := 0;
  v_cost_known boolean := true;
  v_unit_cost numeric(19,4);
  v_giveaway public.inventory_giveaways%rowtype;
  v_movement public.inventory_movements%rowtype;
  v_category_id uuid;
  v_category_name text;
  v_expense public.expenses%rowtype;
  v_expense_date date;
begin
  if v_actor is null or coalesce(auth.role(),'') <> 'authenticated' then
    raise exception 'Authentication is required' using errcode = '42501';
  end if;
  if p_request_id is null then
    raise exception 'A giveaway request identifier is required' using errcode = '22023';
  end if;
  if p_quantity is null or p_quantity <= 0 or p_quantity <> round(p_quantity,3) then
    raise exception 'Giveaway quantity must be positive with up to three decimals' using errcode = '22023';
  end if;
  if p_recipient is not null and length(btrim(p_recipient)) > 200 then
    raise exception 'Recipient must be 200 characters or fewer' using errcode = '22023';
  end if;
  if p_reason is not null and length(btrim(p_reason)) > 1000 then
    raise exception 'Reason must be 1,000 characters or fewer' using errcode = '22023';
  end if;
  if jsonb_typeof(coalesce(p_batch_allocations,'[]'::jsonb)) <> 'array' then
    raise exception 'Batch allocations must be a list' using errcode = '22023';
  end if;

  select * into v_product from public.products where id = p_product_id for update;
  if not found then raise exception 'Product was not found' using errcode = '42501'; end if;
  if coalesce(private.active_business_role(v_product.business_id)::text,'') not in ('owner','manager') then
    raise exception 'Only owners and managers can record giveaways' using errcode = '42501';
  end if;

  select * into v_giveaway from public.inventory_giveaways
  where business_id = v_product.business_id and request_id = p_request_id;
  if found then return v_giveaway; end if;

  if p_quantity > v_product.current_quantity then
    raise exception 'There is not enough stock for this giveaway' using errcode = '23514';
  end if;

  if v_product.batch_tracked then
    if jsonb_array_length(coalesce(p_batch_allocations,'[]'::jsonb)) = 0 then
      raise exception 'Select the batch or batches being given away' using errcode = '22023';
    end if;
    if exists (
      select 1 from jsonb_array_elements(p_batch_allocations) item
      group by (item ->> 'batch_id')::uuid having count(*) > 1
    ) then raise exception 'A batch can only be selected once' using errcode = '22023'; end if;

    for v_allocation in select value from jsonb_array_elements(p_batch_allocations)
    loop
      if nullif(v_allocation ->> 'batch_id','') is null
        or coalesce((v_allocation ->> 'quantity')::numeric,0) <= 0
        or (v_allocation ->> 'quantity')::numeric <> round((v_allocation ->> 'quantity')::numeric,3) then
        raise exception 'Each selected batch needs a positive quantity with up to three decimals' using errcode = '22023';
      end if;
      select * into v_batch from public.inventory_batches
      where id = (v_allocation ->> 'batch_id')::uuid
        and business_id = v_product.business_id and product_id = v_product.id
      for update;
      if not found or v_batch.remaining_quantity < (v_allocation ->> 'quantity')::numeric then
        raise exception 'A selected batch does not have enough stock. Refresh and review quantities.' using errcode = '23514';
      end if;
      v_allocated := v_allocated + (v_allocation ->> 'quantity')::numeric;
      if v_batch.cost_known then
        v_cost := v_cost + round(v_batch.unit_cost * (v_allocation ->> 'quantity')::numeric,4);
      else v_cost_known := false;
      end if;
    end loop;
    if v_allocated <> p_quantity then
      raise exception 'The quantities selected from batches must add up to the giveaway quantity' using errcode = '22023';
    end if;
  else
    if jsonb_array_length(coalesce(p_batch_allocations,'[]'::jsonb)) <> 0 then
      raise exception 'This product is not batch-tracked' using errcode = '22023';
    end if;
    if v_product.cost_source::text = 'unknown' then v_cost_known := false;
    else
      v_unit_cost := v_product.cost_price;
      v_cost := round(v_unit_cost * p_quantity,4);
    end if;
  end if;

  select id,name into v_category_id,v_category_name
  from public.expense_categories
  where business_id = v_product.business_id and lower(name) = lower('Promotional Giveaways')
  for update;
  if v_category_id is null then
    insert into public.expense_categories(business_id,name,is_system)
    values(v_product.business_id,'Promotional Giveaways',true)
    on conflict (business_id,(lower(name))) do update set is_system = true
    returning id,name into v_category_id,v_category_name;
  end if;

  if v_product.batch_tracked then
    for v_allocation in select value from jsonb_array_elements(p_batch_allocations)
    loop
      update public.inventory_batches
      set remaining_quantity = remaining_quantity - (v_allocation ->> 'quantity')::numeric
      where id = (v_allocation ->> 'batch_id')::uuid;
    end loop;
    insert into private.batch_allocation_context(backend_pid,transaction_id)
    values (pg_catalog.pg_backend_pid(),pg_catalog.txid_current())
    on conflict do nothing;
  end if;

  v_movement := public.record_inventory_movement(
    v_product.id,'stock_out'::public.inventory_movement_type,p_quantity,
    'Giveaway' || case when nullif(btrim(p_recipient),'') is null then '' else ' · ' || btrim(p_recipient) end,
    'manual',null
  );

  if v_product.batch_tracked then
    delete from private.batch_allocation_context
    where backend_pid = pg_catalog.pg_backend_pid() and transaction_id = pg_catalog.txid_current();
  end if;

  select (statement_timestamp() at time zone timezone)::date into v_expense_date
  from public.businesses where id = v_product.business_id;

  if v_cost_known and v_cost > 0 then
    insert into public.expenses(
      business_id,category_id,category_name,amount,expense_date,description,notes,created_by,updated_by
    ) values (
      v_product.business_id,v_category_id,v_category_name,v_cost,v_expense_date,
      'Giveaway · ' || v_product.name,
      nullif(concat_ws(' · ',nullif(btrim(p_recipient),''),nullif(btrim(p_reason),'')),''),
      v_actor,v_actor
    ) returning * into v_expense;

    insert into public.expense_audit(business_id,expense_id,action,actor_user_id,after_data)
    values(v_product.business_id,v_expense.id,'created',v_actor,to_jsonb(v_expense));
  end if;

  insert into public.inventory_giveaways(
    business_id,product_id,movement_id,request_id,quantity,recipient,reason,total_cost,cost_known,expense_id,created_by
  ) values (
    v_product.business_id,v_product.id,v_movement.id,p_request_id,p_quantity,
    nullif(btrim(p_recipient),''),nullif(btrim(p_reason),''),
    case when v_cost_known then v_cost else null end,v_cost_known,v_expense.id,v_actor
  ) returning * into v_giveaway;

  if v_product.batch_tracked then
    for v_allocation in select value from jsonb_array_elements(p_batch_allocations)
    loop
      select * into v_batch from public.inventory_batches
      where id = (v_allocation ->> 'batch_id')::uuid
        and business_id = v_product.business_id and product_id = v_product.id;
      insert into public.inventory_giveaway_allocations(
        business_id,giveaway_id,product_id,batch_id,quantity,unit_cost_snapshot,total_cost_snapshot,cost_known
      ) values (
        v_product.business_id,v_giveaway.id,v_product.id,v_batch.id,
        (v_allocation ->> 'quantity')::numeric,
        case when v_batch.cost_known then v_batch.unit_cost else null end,
        case when v_batch.cost_known then round(v_batch.unit_cost * (v_allocation ->> 'quantity')::numeric,4) else null end,
        v_batch.cost_known
      );
    end loop;
  else
    insert into public.inventory_giveaway_allocations(
      business_id,giveaway_id,product_id,batch_id,quantity,unit_cost_snapshot,total_cost_snapshot,cost_known
    ) values (
      v_product.business_id,v_giveaway.id,v_product.id,null,p_quantity,
      case when v_cost_known then v_unit_cost else null end,
      case when v_cost_known then v_cost else null end,v_cost_known
    );
  end if;

  if v_product.batch_tracked then perform private.rebuild_product_weighted_average(v_product.id); end if;
  return v_giveaway;
end;
$basis$;

revoke all on function public.record_inventory_giveaway(uuid,numeric,text,text,jsonb,uuid) from public,anon,authenticated;
grant execute on function public.record_inventory_giveaway(uuid,numeric,text,text,jsonb,uuid) to authenticated;

comment on table public.inventory_giveaways is
  'Promotional stock giveaways. The linked expense records known inventory cost as a promotional expense; unknown costs remain visibly uncosted.';


-- Giveaway expenses are the accounting record for stock already removed.
-- They cannot be edited or voided independently of the immutable giveaway.
create function private.prevent_giveaway_expense_mutation()
returns trigger
language plpgsql
security definer
set search_path = ''
as $basis$
begin
  if exists (
    select 1 from public.inventory_giveaways giveaway
    where giveaway.business_id = old.business_id and giveaway.expense_id = old.id
  ) then
    raise exception 'Giveaway expenses cannot be edited or voided independently'
      using errcode = '23514';
  end if;
  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$basis$;

revoke all on function private.prevent_giveaway_expense_mutation() from public,anon,authenticated;
create trigger expenses_protect_giveaway_cost
before update or delete on public.expenses
for each row execute function private.prevent_giveaway_expense_mutation();


-- A giveaway also consumes a production batch's historical cost basis.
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
    join public.recipes recipe on recipe.id = batch.recipe_id and recipe.business_id = batch.business_id
    where batch.id = any(array_remove(v_batch_ids, null))
    order by recipe.product_id
  loop
    perform 1 from public.products product where product.id = v_product_id for update;
  end loop;

  for v_batch_id in
    select distinct ids.batch_id from unnest(array_remove(v_batch_ids, null)) as ids(batch_id)
  loop
    if exists (
      select 1 from public.inventory_batches lot
      join public.sale_item_batch_allocations allocation
        on allocation.batch_id = lot.id and allocation.business_id = lot.business_id
      where lot.source_type = 'production' and lot.source_reference = v_batch_id
    ) or exists (
      select 1 from public.inventory_batches lot
      join public.inventory_write_off_allocations allocation
        on allocation.batch_id = lot.id and allocation.business_id = lot.business_id
      where lot.source_type = 'production' and lot.source_reference = v_batch_id
    ) or exists (
      select 1 from public.inventory_batches lot
      join public.inventory_giveaway_allocations allocation
        on allocation.batch_id = lot.id and allocation.business_id = lot.business_id
      where lot.source_type = 'production' and lot.source_reference = v_batch_id
    ) then
      raise exception 'Production costs cannot be changed after stock from this batch has been sold, written off, or given away'
        using errcode = '23514';
    end if;
  end loop;

  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$basis$;

revoke all on function private.prevent_late_production_cost_changes() from public,anon,authenticated;
