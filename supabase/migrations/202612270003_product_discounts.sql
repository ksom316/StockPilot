-- Product discounts with role-enforced sale pricing and immutable sale-line snapshots.
create table public.product_discounts (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null,
  product_id uuid not null,
  title text not null check (title = btrim(title) and length(title) between 1 and 120),
  discount_type text not null check (discount_type in ('percentage','fixed')),
  discount_value numeric(19,4) not null check (discount_value > 0),
  starts_at timestamptz not null default now(),
  ends_at timestamptz,
  is_active boolean not null default true,
  created_by uuid not null references public.profiles(id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_by uuid not null references public.profiles(id) on delete restrict,
  updated_at timestamptz not null default now(),
  constraint product_discounts_time_check check (ends_at is null or ends_at > starts_at),
  constraint product_discounts_value_check check (
    (discount_type = 'percentage' and discount_value <= 100)
    or (discount_type = 'fixed' and discount_value <= 999999999999999.9999)
  ),
  constraint product_discounts_business_id_id_key unique (business_id,id),
  constraint product_discounts_product_unique unique (business_id,product_id),
  constraint product_discounts_product_fk foreign key (business_id,product_id)
    references public.products(business_id,id) on delete restrict
);

create index product_discounts_active_idx
  on public.product_discounts(business_id,product_id,starts_at,ends_at)
  where is_active;

alter table public.product_discounts enable row level security;
revoke all on public.product_discounts from public,anon,authenticated;
grant select on public.product_discounts to authenticated;
create policy product_discounts_select_member
on public.product_discounts for select to authenticated
using ((select private.is_active_business_member(business_id)));

alter table public.sale_items
  add column discount_id_snapshot uuid,
  add column list_unit_price_snapshot numeric(19,4) not null default 0 check (list_unit_price_snapshot >= 0),
  add column discount_amount_snapshot numeric(19,4) not null default 0 check (discount_amount_snapshot >= 0),
  add column discount_title_snapshot text,
  add column discount_type_snapshot text check (discount_type_snapshot is null or discount_type_snapshot in ('percentage','fixed')),
  add column discount_value_snapshot numeric(19,4) check (discount_value_snapshot is null or discount_value_snapshot > 0),
  add constraint sale_items_discount_snapshot_pair_check check (
    (discount_id_snapshot is null and discount_title_snapshot is null and discount_type_snapshot is null and discount_value_snapshot is null)
    or (discount_id_snapshot is not null and discount_title_snapshot is not null and discount_type_snapshot is not null and discount_value_snapshot is not null)
  ),
  add constraint sale_items_discount_fk foreign key (business_id,discount_id_snapshot)
    references public.product_discounts(business_id,id) on delete restrict;

update public.sale_items
set list_unit_price_snapshot = unit_price,
    discount_amount_snapshot = 0;

create function public.save_product_discount(
  p_product_id uuid,
  p_title text,
  p_discount_type text,
  p_discount_value numeric,
  p_starts_at timestamptz default now(),
  p_ends_at timestamptz default null,
  p_is_active boolean default true
)
returns public.product_discounts
language plpgsql
security definer
set search_path = ''
as $basis$
declare
  v_actor uuid := auth.uid();
  v_product public.products%rowtype;
  v_discount public.product_discounts%rowtype;
begin
  if v_actor is null or coalesce(auth.role(),'') <> 'authenticated' then
    raise exception 'Authentication is required' using errcode = '42501';
  end if;
  select * into v_product from public.products where id = p_product_id for update;
  if not found then raise exception 'Product was not found' using errcode = '42501'; end if;
  if coalesce(private.active_business_role(v_product.business_id)::text,'') not in ('owner','manager') then
    raise exception 'Only owners and managers can manage discounts' using errcode = '42501';
  end if;
  if p_title is null or length(btrim(p_title)) not between 1 and 120
    or p_discount_type not in ('percentage','fixed')
    or p_discount_value is null or p_discount_value <= 0
    or p_discount_value <> round(p_discount_value,4)
    or p_discount_value > 999999999999999.9999
    or (p_discount_type = 'percentage' and p_discount_value > 100)
    or p_starts_at is null
    or (p_ends_at is not null and p_ends_at <= p_starts_at) then
    raise exception 'Check the discount details and try again' using errcode = '22023';
  end if;
  insert into public.product_discounts (
    business_id,product_id,title,discount_type,discount_value,starts_at,ends_at,is_active,created_by,updated_by
  ) values (
    v_product.business_id,v_product.id,btrim(p_title),p_discount_type,p_discount_value,p_starts_at,p_ends_at,coalesce(p_is_active,true),v_actor,v_actor
  )
  on conflict (business_id,product_id) do update set
    title = excluded.title, discount_type = excluded.discount_type,
    discount_value = excluded.discount_value, starts_at = excluded.starts_at,
    ends_at = excluded.ends_at, is_active = excluded.is_active,
    updated_by = v_actor, updated_at = now()
  returning * into v_discount;
  return v_discount;
end;
$basis$;

revoke all on function public.save_product_discount(uuid,text,text,numeric,timestamptz,timestamptz,boolean) from public,anon,authenticated;
grant execute on function public.save_product_discount(uuid,text,text,numeric,timestamptz,timestamptz,boolean) to authenticated;

create function private.snapshot_sale_item_discount()
returns trigger
language plpgsql
security definer
set search_path = ''
as $basis$
declare
  v_product public.products%rowtype;
  v_discount public.product_discounts%rowtype;
  v_role public.business_role;
  v_list_price numeric(19,4);
  v_expected_price numeric(19,4);
begin
  select * into v_product
  from public.products
  where id = new.product_id and business_id = new.business_id;
  if not found then raise exception 'Sale product was not found' using errcode = '23503'; end if;

  v_list_price := v_product.selling_price;
  if coalesce(new.selling_unit,v_product.base_unit) <> v_product.base_unit then
    select selling_price into v_list_price
    from public.product_selling_units
    where product_id = v_product.id and business_id = v_product.business_id
      and unit = new.selling_unit;
    if v_list_price is null then
      raise exception 'The selected selling unit is no longer available' using errcode = '22023';
    end if;
  end if;

  select * into v_discount
  from public.product_discounts
  where business_id = new.business_id and product_id = new.product_id
    and is_active and starts_at <= statement_timestamp()
    and (ends_at is null or ends_at > statement_timestamp());

  v_role := private.active_business_role(new.business_id);
  if found then
    v_expected_price := case
      when v_discount.discount_type = 'percentage'
        then round(v_list_price * (1 - v_discount.discount_value / 100),4)
      else greatest(0,round(v_list_price - v_discount.discount_value,4))
    end;
    if v_role not in ('owner','manager') and new.unit_price <> v_expected_price then
      raise exception 'This product has an active discount. Use the displayed discounted price.' using errcode = '42501';
    end if;
    if new.unit_price = v_expected_price then
      new.discount_id_snapshot := v_discount.id;
      new.discount_title_snapshot := v_discount.title;
      new.discount_type_snapshot := v_discount.discount_type;
      new.discount_value_snapshot := v_discount.discount_value;
    end if;
  elsif new.unit_price < v_list_price and v_role not in ('owner','manager') then
    raise exception 'Only owners and managers can apply a manual discount' using errcode = '42501';
  end if;

  new.list_unit_price_snapshot := v_list_price;
  new.discount_amount_snapshot := greatest(0,round(v_list_price - new.unit_price,4));
  return new;
end;
$basis$;

revoke all on function private.snapshot_sale_item_discount() from public,anon,authenticated;
create trigger sale_items_snapshot_discount
before insert on public.sale_items
for each row execute function private.snapshot_sale_item_discount();

comment on table public.product_discounts is
  'One configurable product discount per product. Active discounts are visible to all workspace members; only owners and managers can change them.';
comment on column public.sale_items.discount_amount_snapshot is
  'Per-unit difference between the catalog selling price and the actual transaction price, snapshotted when the sale was recorded.';
