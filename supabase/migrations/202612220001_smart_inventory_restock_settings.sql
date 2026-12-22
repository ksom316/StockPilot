-- Per-business Smart Inventory restock warning configuration.
-- The default is seven days; owners and managers can change it from Smart Inventory.

create table public.smart_inventory_settings (
  business_id uuid primary key references public.businesses (id) on delete cascade,
  restock_warning_days integer not null default 7
    check (restock_warning_days between 1 and 365),
  updated_at timestamptz not null default now(),
  updated_by uuid references public.profiles (id) on delete set null
);

alter table public.smart_inventory_settings enable row level security;
revoke all on table public.smart_inventory_settings from public, anon, authenticated;

create function public.get_smart_inventory_restock_days(p_business_id uuid)
returns integer
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_role public.business_role;
  v_enabled boolean;
  v_days integer;
begin
  if (select auth.uid()) is null or (select auth.role()) <> 'authenticated' then
    raise exception 'An authenticated user is required' using errcode = '42501';
  end if;

  v_role := private.active_business_role(p_business_id);
  if v_role is null or v_role not in ('owner', 'manager', 'employee') then
    raise exception 'Smart Inventory access is required' using errcode = '42501';
  end if;

  select coalesce(bool_or(module.enabled), false)
  into v_enabled
  from public.business_modules as module
  where module.business_id = p_business_id
    and module.module = 'smart_insights';

  if not v_enabled then
    raise exception 'Smart Inventory is not enabled for this business' using errcode = '42501';
  end if;

  select settings.restock_warning_days
  into v_days
  from public.smart_inventory_settings as settings
  where settings.business_id = p_business_id;

  return coalesce(v_days, 7);
end;
$$;

create function public.set_smart_inventory_restock_days(
  p_business_id uuid,
  p_restock_warning_days integer
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role public.business_role;
  v_enabled boolean;
begin
  if (select auth.uid()) is null or (select auth.role()) <> 'authenticated' then
    raise exception 'An authenticated user is required' using errcode = '42501';
  end if;

  if p_restock_warning_days is null or p_restock_warning_days not between 1 and 365 then
    raise exception 'Restock warning must be between 1 and 365 days' using errcode = '22023';
  end if;

  v_role := private.active_business_role(p_business_id);
  if v_role is null or v_role not in ('owner', 'manager') then
    raise exception 'Owner or manager access is required to change Smart Inventory settings' using errcode = '42501';
  end if;

  select coalesce(bool_or(module.enabled), false)
  into v_enabled
  from public.business_modules as module
  where module.business_id = p_business_id
    and module.module = 'smart_insights';

  if not v_enabled then
    raise exception 'Smart Inventory is not enabled for this business' using errcode = '42501';
  end if;

  insert into public.smart_inventory_settings (
    business_id, restock_warning_days, updated_at, updated_by
  ) values (
    p_business_id, p_restock_warning_days, now(), (select auth.uid())
  )
  on conflict (business_id) do update
  set restock_warning_days = excluded.restock_warning_days,
      updated_at = excluded.updated_at,
      updated_by = excluded.updated_by;

  return p_restock_warning_days;
end;
$$;

revoke all on function public.get_smart_inventory_restock_days(uuid) from public, anon, authenticated;
grant execute on function public.get_smart_inventory_restock_days(uuid) to authenticated;
revoke all on function public.set_smart_inventory_restock_days(uuid, integer) from public, anon, authenticated;
grant execute on function public.set_smart_inventory_restock_days(uuid, integer) to authenticated;

comment on table public.smart_inventory_settings is
  'Per-business Smart Inventory configuration, including the sales-velocity-based restock warning horizon.';
