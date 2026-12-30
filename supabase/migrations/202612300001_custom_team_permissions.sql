-- Basis: owner-controlled per-member permissions with constrained manager delegation.
create table public.team_member_permission_overrides (
  business_id uuid not null references public.businesses(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  permission_key text not null,
  allowed boolean not null,
  updated_by uuid not null references public.profiles(id) on delete restrict,
  updated_at timestamptz not null default now(),
  primary key (business_id, user_id, permission_key),
  constraint team_member_permission_key_check check (permission_key in (
    'products.view','products.manage','inventory.view','inventory.adjust',
    'sales.view','sales.record','customers.view','customers.create','customers.manage',
    'purchasing.view','purchasing.manage','finance.view','finance.manage','team.manage'
  ))
);
create table public.team_manager_delegatable_permissions (
  business_id uuid not null references public.businesses(id) on delete cascade,
  permission_key text not null,
  enabled boolean not null default true,
  updated_by uuid not null references public.profiles(id) on delete restrict,
  updated_at timestamptz not null default now(),
  primary key (business_id, permission_key),
  constraint team_manager_delegatable_key_check check (permission_key in (
    'products.view','products.manage','inventory.view','inventory.adjust',
    'sales.view','sales.record','customers.view','customers.create','customers.manage',
    'purchasing.view','purchasing.manage','finance.view','finance.manage'
  ))
);
alter table public.team_member_permission_overrides enable row level security;
alter table public.team_manager_delegatable_permissions enable row level security;
revoke all on table public.team_member_permission_overrides from public, anon, authenticated;
revoke all on table public.team_manager_delegatable_permissions from public, anon, authenticated;

create or replace function private.default_business_permission(p_role public.business_role, p_key text)
returns boolean language sql immutable set search_path = '' as $$
  select case p_key
    when 'products.view' then p_role in ('owner','manager','employee','cashier')
    when 'products.manage' then p_role in ('owner','manager','employee')
    when 'inventory.view' then p_role in ('owner','manager','employee','cashier')
    when 'inventory.adjust' then p_role in ('owner','manager','employee')
    when 'sales.view' then p_role in ('owner','manager','employee','cashier')
    when 'sales.record' then p_role in ('owner','manager','employee','cashier')
    when 'customers.view' then p_role in ('owner','manager')
    when 'customers.create' then p_role in ('owner','manager','employee','cashier')
    when 'customers.manage' then p_role in ('owner','manager')
    when 'purchasing.view' then p_role in ('owner','manager','employee')
    when 'purchasing.manage' then p_role in ('owner','manager')
    when 'finance.view' then p_role in ('owner','manager')
    when 'finance.manage' then p_role in ('owner','manager')
    when 'team.manage' then p_role in ('owner','manager')
    else false
  end;
$$;

create or replace function private.has_business_permission(
  p_business_id uuid, p_permission_key text, p_user_id uuid default auth.uid()
)
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare v_role public.business_role; v_allowed boolean; v_module text;
begin
  if p_business_id is null or p_user_id is null then return false; end if;
  select member.role into v_role from public.business_members member
  where member.business_id = p_business_id and member.user_id = p_user_id and member.status = 'active';
  if v_role is null then return false; end if;
  if p_permission_key not in (
    'products.view','products.manage','inventory.view','inventory.adjust',
    'sales.view','sales.record','customers.view','customers.create','customers.manage',
    'purchasing.view','purchasing.manage','finance.view','finance.manage','team.manage'
  ) then return false; end if;
  if v_role = 'owner' then return true; end if;
  v_module := case
    when p_permission_key like 'sales.%' then 'sales'
    when p_permission_key like 'customers.%' then 'customers'
    when p_permission_key like 'purchasing.%' then 'purchasing'
    when p_permission_key like 'finance.%' then 'expenses'
    when p_permission_key = 'team.manage' then 'team'
    else null end;
  if v_module is not null and not exists (
    select 1 from public.business_modules module
    where module.business_id = p_business_id and module.module::text = v_module and module.enabled
  ) then return false; end if;
  select override.allowed into v_allowed
  from public.team_member_permission_overrides override
  where override.business_id = p_business_id and override.user_id = p_user_id
    and override.permission_key = p_permission_key;
  if found then return v_allowed; end if;
  return private.default_business_permission(v_role, p_permission_key);
end;
$$;

revoke all on function private.default_business_permission(public.business_role,text) from public, anon, authenticated;
revoke all on function private.has_business_permission(uuid,text,uuid) from public, anon, authenticated;
grant execute on function private.has_business_permission(uuid,text,uuid) to authenticated;

create or replace function public.get_team_member_permissions(p_business_id uuid, p_user_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_actor public.business_role; v_target public.business_role; v_items jsonb;
begin
  v_actor := private.require_team_admin(p_business_id);
  select role into v_target from public.business_members
  where business_id = p_business_id and user_id = p_user_id and status = 'active';
  if v_target is null or v_target = 'owner' then raise exception 'Team member is unavailable' using errcode = '42501'; end if;
  if v_actor = 'manager' and v_target not in ('employee','cashier') then
    raise exception 'Managers may view permissions only for employees and cashiers' using errcode = '42501';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'key', keys.permission_key,
    'label', keys.label,
    'defaultAllowed', private.default_business_permission(v_target, keys.permission_key),
    'allowed', private.has_business_permission(p_business_id, keys.permission_key, p_user_id),
    'overridden', override.permission_key is not null,
    'managerDelegatable', exists(select 1 from public.team_manager_delegatable_permissions delegation
      where delegation.business_id = p_business_id and delegation.permission_key = keys.permission_key and delegation.enabled)
  ) order by keys.sort_order), '[]'::jsonb)
  into v_items
  from (values
    (1,'products.view','View products'),(2,'products.manage','Create and edit products'),
    (3,'inventory.view','View stock'),(4,'inventory.adjust','Adjust stock'),
    (5,'sales.view','View sales'),(6,'sales.record','Record sales'),
    (7,'customers.view','View customers'),(8,'customers.create','Add customers'),
    (9,'customers.manage','Edit and deactivate customers'),
    (10,'purchasing.view','View purchasing'),(11,'purchasing.manage','Manage suppliers and purchases'),
    (12,'finance.view','View finances'),(13,'finance.manage','Manage expenses'),
    (14,'team.manage','Manage team')
  ) as keys(sort_order,permission_key,label)
  left join public.team_member_permission_overrides override
    on override.business_id = p_business_id and override.user_id = p_user_id
    and override.permission_key = keys.permission_key;
  return jsonb_build_object('businessId',p_business_id,'userId',p_user_id,'role',v_target,
    'permissions',v_items,
    'delegatableKeys',coalesce((select jsonb_agg(permission_key order by permission_key)
      from public.team_manager_delegatable_permissions where business_id=p_business_id and enabled),'[]'::jsonb));
end;
$$;

create or replace function public.set_team_member_permissions(
  p_business_id uuid, p_user_id uuid, p_permissions jsonb
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_actor public.business_role; v_target public.business_role; v_item record; v_count integer := 0;
begin
  if p_permissions is null or jsonb_typeof(p_permissions) <> 'object' then
    raise exception 'Permissions must be an object of permission keys and boolean values' using errcode = '22023';
  end if;
  v_actor := private.require_team_admin(p_business_id);
  select role into v_target from public.business_members
  where business_id=p_business_id and user_id=p_user_id and status='active' for update;
  if v_target is null or v_target='owner' or p_user_id=(select auth.uid()) then
    raise exception 'This team member cannot be changed' using errcode = '42501';
  end if;
  if v_actor='manager' and v_target not in ('employee','cashier') then
    raise exception 'Managers may change permissions only for employees and cashiers' using errcode = '42501';
  end if;
  for v_item in select key, value from jsonb_each(p_permissions) loop
    if v_item.key not in (
      'products.view','products.manage','inventory.view','inventory.adjust',
      'sales.view','sales.record','customers.view','customers.create','customers.manage',
      'purchasing.view','purchasing.manage','finance.view','finance.manage'
    ) or jsonb_typeof(v_item.value) <> 'boolean' then
      raise exception 'An invalid permission was supplied' using errcode = '22023';
    end if;
    if v_actor='manager' and not exists (
      select 1 from public.team_manager_delegatable_permissions d
      where d.business_id=p_business_id and d.permission_key=v_item.key and d.enabled
    ) then raise exception 'The owner has not authorised you to change this permission' using errcode = '42501'; end if;
    insert into public.team_member_permission_overrides(business_id,user_id,permission_key,allowed,updated_by)
    values(p_business_id,p_user_id,v_item.key,(v_item.value='true'),(select auth.uid()))
    on conflict(business_id,user_id,permission_key) do update
      set allowed=excluded.allowed,updated_by=excluded.updated_by,updated_at=now();
    v_count := v_count + 1;
  end loop;
  return public.get_team_member_permissions(p_business_id,p_user_id);
end;
$$;

create or replace function public.set_manager_delegatable_permissions(p_business_id uuid, p_permission_keys text[])
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_role public.business_role; v_key text;
begin
  v_role := private.require_team_admin(p_business_id);
  if v_role <> 'owner' then raise exception 'Only the owner can authorise manager delegation' using errcode = '42501'; end if;
  if p_permission_keys is null then raise exception 'Permission list is required' using errcode = '22023'; end if;
  if exists(select 1 from unnest(p_permission_keys) key where key not in (
    'products.view','products.manage','inventory.view','inventory.adjust',
    'sales.view','sales.record','customers.view','customers.create','customers.manage',
    'purchasing.view','purchasing.manage','finance.view','finance.manage'
  )) then raise exception 'An invalid delegatable permission was supplied' using errcode = '22023'; end if;
  delete from public.team_manager_delegatable_permissions where business_id=p_business_id;
  foreach v_key in array p_permission_keys loop
    insert into public.team_manager_delegatable_permissions(business_id,permission_key,enabled,updated_by)
    values(p_business_id,v_key,true,(select auth.uid()))
    on conflict(business_id,permission_key) do update set enabled=true,updated_by=excluded.updated_by,updated_at=now();
  end loop;
  return jsonb_build_object('businessId',p_business_id,'delegatableKeys',to_jsonb(p_permission_keys));
end;
$$;

revoke all on function public.get_team_member_permissions(uuid,uuid) from public,anon;
revoke all on function public.set_team_member_permissions(uuid,uuid,jsonb) from public,anon;
revoke all on function public.set_manager_delegatable_permissions(uuid,text[]) from public,anon;
grant execute on function public.get_team_member_permissions(uuid,uuid) to authenticated;
grant execute on function public.set_team_member_permissions(uuid,uuid,jsonb) to authenticated;
grant execute on function public.set_manager_delegatable_permissions(uuid,text[]) to authenticated;
