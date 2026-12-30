-- Owner-managed role defaults, per-member exceptions, and account-level workspace hint preference.

create table public.team_role_permission_overrides (
  business_id uuid not null references public.businesses(id) on delete cascade,
  role public.business_role not null check (role in ('manager','employee','cashier')),
  permission_key text not null check (permission_key in (
    'products.view','products.manage','inventory.view','inventory.adjust',
    'sales.view','sales.record','customers.view','customers.create','customers.manage',
    'purchasing.view','purchasing.record','purchasing.manage',
    'finance.view','finance.manage','analytics.view','ai_analyst.view','team.manage'
  )),
  allowed boolean not null,
  updated_by uuid not null references public.profiles(id) on delete restrict,
  updated_at timestamptz not null default now(),
  primary key (business_id, role, permission_key)
);
alter table public.team_role_permission_overrides enable row level security;
revoke all on table public.team_role_permission_overrides from public, anon, authenticated;

create table public.account_preferences (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  workspace_hint_dismissed boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.account_preferences enable row level security;
revoke all on table public.account_preferences from public, anon, authenticated;
grant select, insert, update on table public.account_preferences to authenticated;
create policy account_preferences_select_own on public.account_preferences
  for select to authenticated using ((select auth.uid()) = user_id);
create policy account_preferences_insert_own on public.account_preferences
  for insert to authenticated with check ((select auth.uid()) = user_id);
create policy account_preferences_update_own on public.account_preferences
  for update to authenticated using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);
create trigger account_preferences_set_updated_at
before update on public.account_preferences
for each row execute function private.set_updated_at();

create or replace function private.has_business_permission(
  p_business_id uuid,
  p_permission_key text,
  p_user_id uuid default auth.uid()
)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_role public.business_role;
  v_allowed boolean;
  v_module text;
begin
  if p_business_id is null or p_user_id is null then return false; end if;

  select member.role into v_role
  from public.business_members as member
  where member.business_id = p_business_id
    and member.user_id = p_user_id
    and member.status = 'active';
  if v_role is null then return false; end if;

  if p_permission_key not in (
    'products.view','products.manage','inventory.view','inventory.adjust',
    'sales.view','sales.record','customers.view','customers.create','customers.manage',
    'purchasing.view','purchasing.record','purchasing.manage',
    'finance.view','finance.manage','analytics.view','ai_analyst.view','team.manage'
  ) then return false; end if;

  v_module := case
    when p_permission_key like 'sales.%' then 'sales'
    when p_permission_key like 'customers.%' then 'customers'
    when p_permission_key like 'purchasing.%' then 'purchasing'
    when p_permission_key like 'finance.%' then 'expenses'
    when p_permission_key = 'analytics.view' then 'analytics'
    when p_permission_key = 'ai_analyst.view' then 'ai_analyst'
    when p_permission_key = 'team.manage' then 'team'
    else null
  end;

  -- Optional modules remain disabled for everyone until the owner enables them.
  if v_module is not null and not exists (
    select 1 from public.business_modules as module
    where module.business_id = p_business_id
      and module.module::text = v_module
      and module.enabled
  ) then return false; end if;

  if v_role = 'owner' then return true; end if;

  -- Individual exceptions take priority over role defaults, even after a role change.
  select member_override.allowed into v_allowed
  from public.team_member_permission_overrides as member_override
  where member_override.business_id = p_business_id
    and member_override.user_id = p_user_id
    and member_override.permission_key = p_permission_key;
  if found then return v_allowed; end if;

  -- Owner-configured role defaults take priority over the built-in starting defaults.
  select role_override.allowed into v_allowed
  from public.team_role_permission_overrides as role_override
  where role_override.business_id = p_business_id
    and role_override.role = v_role
    and role_override.permission_key = p_permission_key;
  if found then return v_allowed; end if;

  return private.default_business_permission(v_role, p_permission_key);
end;
$$;

revoke all on function private.has_business_permission(uuid,text,uuid) from public, anon, authenticated;
grant execute on function private.has_business_permission(uuid,text,uuid) to authenticated;

create or replace function public.get_team_role_permissions(p_business_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_actor public.business_role;
  v_result jsonb;
begin
  v_actor := private.require_team_admin(p_business_id);
  if v_actor <> 'owner' then
    raise exception 'Only the owner can manage role permissions' using errcode = '42501';
  end if;

  select coalesce(jsonb_agg(
    jsonb_build_object(
      'role', role_item.role,
      'permissions', (
        select coalesce(jsonb_agg(jsonb_build_object(
          'key', permission_item.permission_key,
          'label', permission_item.label,
          'defaultAllowed', private.default_business_permission(role_item.role, permission_item.permission_key),
          'allowed', coalesce(role_override.allowed, private.default_business_permission(role_item.role, permission_item.permission_key)),
          'overridden', role_override.permission_key is not null
        ) order by permission_item.sort_order), '[]'::jsonb)
        from (values
          (1,'products.view','View products'),
          (2,'products.manage','Create and edit products'),
          (3,'inventory.view','View stock'),
          (4,'inventory.adjust','Adjust stock'),
          (5,'sales.view','View sales'),
          (6,'sales.record','Record sales'),
          (7,'customers.view','View customers'),
          (8,'customers.create','Add customers'),
          (9,'customers.manage','Edit and deactivate customers'),
          (10,'purchasing.view','View purchasing'),
          (11,'purchasing.record','Record purchases'),
          (12,'purchasing.manage','Manage suppliers and purchasing'),
          (13,'finance.view','View finances'),
          (14,'finance.manage','Manage expenses'),
          (15,'analytics.view','View analytics'),
          (16,'ai_analyst.view','Use AI Analyst'),
          (17,'team.manage','Manage team')
        ) permission_item(sort_order,permission_key,label)
        left join public.team_role_permission_overrides role_override
          on role_override.business_id = p_business_id
          and role_override.role = role_item.role
          and role_override.permission_key = permission_item.permission_key
      )
    ) order by role_item.sort_order
  ), '[]'::jsonb)
  into v_result
  from (values
    (1,'manager'::public.business_role),
    (2,'employee'::public.business_role),
    (3,'cashier'::public.business_role)
  ) role_item(sort_order,role);

  return jsonb_build_object('businessId',p_business_id,'roles',v_result);
end;
$$;

create or replace function public.set_team_role_permissions(
  p_business_id uuid,
  p_role public.business_role,
  p_permissions jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor public.business_role;
  v_item record;
begin
  v_actor := private.require_team_admin(p_business_id);
  if v_actor <> 'owner' then
    raise exception 'Only the owner can manage role permissions' using errcode = '42501';
  end if;
  if p_role not in ('manager','employee','cashier') then
    raise exception 'Choose Manager, Employee, or Cashier' using errcode = '22023';
  end if;
  if p_permissions is null or jsonb_typeof(p_permissions) <> 'object' then
    raise exception 'Permissions must be an object' using errcode = '22023';
  end if;

  for v_item in select key, value from jsonb_each(p_permissions) loop
    if v_item.key not in (
      'products.view','products.manage','inventory.view','inventory.adjust',
      'sales.view','sales.record','customers.view','customers.create','customers.manage',
      'purchasing.view','purchasing.record','purchasing.manage',
      'finance.view','finance.manage','analytics.view','ai_analyst.view','team.manage'
    ) then
      raise exception 'An invalid permission was supplied' using errcode = '22023';
    end if;

    if v_item.value = 'null'::jsonb then
      delete from public.team_role_permission_overrides
      where business_id = p_business_id and role = p_role and permission_key = v_item.key;
    elsif jsonb_typeof(v_item.value) = 'boolean' then
      insert into public.team_role_permission_overrides(business_id,role,permission_key,allowed,updated_by)
      values(p_business_id,p_role,v_item.key,(v_item.value = 'true'::jsonb),(select auth.uid()))
      on conflict(business_id,role,permission_key) do update
        set allowed = excluded.allowed, updated_by = excluded.updated_by, updated_at = now();
    else
      raise exception 'Permission values must be true, false, or null' using errcode = '22023';
    end if;
  end loop;

  return public.get_team_role_permissions(p_business_id);
end;
$$;

revoke all on function public.get_team_role_permissions(uuid) from public, anon;
revoke all on function public.set_team_role_permissions(uuid,public.business_role,jsonb) from public, anon;
grant execute on function public.get_team_role_permissions(uuid) to authenticated;
grant execute on function public.set_team_role_permissions(uuid,public.business_role,jsonb) to authenticated;


-- Keep member permission reset semantics and report effective role defaults accurately.
create or replace function public.get_team_member_permissions(p_business_id uuid, p_user_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_actor public.business_role;
  v_target public.business_role;
  v_items jsonb;
begin
  v_actor := private.require_team_admin(p_business_id);
  select role into v_target
  from public.business_members
  where business_id = p_business_id and user_id = p_user_id and status = 'active';

  if v_target is null or v_target = 'owner' then
    raise exception 'Team member is unavailable' using errcode = '42501';
  end if;
  if v_actor = 'manager' and v_target not in ('employee','cashier') then
    raise exception 'Managers may view permissions only for employees and cashiers' using errcode = '42501';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'key', permission_item.permission_key,
    'label', permission_item.label,
    'defaultAllowed', coalesce(role_override.allowed, private.default_business_permission(v_target, permission_item.permission_key)),
    'allowed', private.has_business_permission(p_business_id, permission_item.permission_key, p_user_id),
    'overridden', member_override.permission_key is not null,
    'managerDelegatable', exists (
      select 1 from public.team_manager_delegatable_permissions delegation
      where delegation.business_id = p_business_id
        and delegation.permission_key = permission_item.permission_key
        and delegation.enabled
    )
  ) order by permission_item.sort_order), '[]'::jsonb)
  into v_items
  from (values
    (1,'products.view','View products'),
    (2,'products.manage','Create and edit products'),
    (3,'inventory.view','View stock'),
    (4,'inventory.adjust','Adjust stock'),
    (5,'sales.view','View sales'),
    (6,'sales.record','Record sales'),
    (7,'customers.view','View customers'),
    (8,'customers.create','Add customers'),
    (9,'customers.manage','Edit and deactivate customers'),
    (10,'purchasing.view','View purchasing'),
    (11,'purchasing.record','Record purchases'),
    (12,'purchasing.manage','Manage suppliers and purchasing'),
    (13,'finance.view','View finances'),
    (14,'finance.manage','Manage expenses'),
    (15,'analytics.view','View analytics'),
    (16,'ai_analyst.view','Use AI Analyst'),
    (17,'team.manage','Manage team')
  ) permission_item(sort_order, permission_key, label)
  left join public.team_member_permission_overrides member_override
    on member_override.business_id = p_business_id
    and member_override.user_id = p_user_id
    and member_override.permission_key = permission_item.permission_key
  left join public.team_role_permission_overrides role_override
    on role_override.business_id = p_business_id
    and role_override.role = v_target
    and role_override.permission_key = permission_item.permission_key;

  return jsonb_build_object(
    'businessId', p_business_id,
    'userId', p_user_id,
    'role', v_target,
    'permissions', v_items,
    'delegatableKeys', coalesce((
      select jsonb_agg(permission_key order by permission_key)
      from public.team_manager_delegatable_permissions
      where business_id = p_business_id and enabled
    ), '[]'::jsonb)
  );
end;
$$;

create or replace function public.set_team_member_permissions(
  p_business_id uuid,
  p_user_id uuid,
  p_permissions jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor public.business_role;
  v_target public.business_role;
  v_item record;
begin
  if p_permissions is null or jsonb_typeof(p_permissions) <> 'object' then
    raise exception 'Permissions must be an object of permission keys and values' using errcode = '22023';
  end if;

  v_actor := private.require_team_admin(p_business_id);
  select role into v_target
  from public.business_members
  where business_id = p_business_id and user_id = p_user_id and status = 'active'
  for update;

  if v_target is null or v_target = 'owner' or p_user_id = (select auth.uid()) then
    raise exception 'This team member cannot be changed' using errcode = '42501';
  end if;
  if v_actor = 'manager' and v_target not in ('employee','cashier') then
    raise exception 'Managers may change permissions only for employees and cashiers' using errcode = '42501';
  end if;

  for v_item in select key, value from jsonb_each(p_permissions) loop
    if v_item.key not in (
      'products.view','products.manage','inventory.view','inventory.adjust',
      'sales.view','sales.record','customers.view','customers.create','customers.manage',
      'purchasing.view','purchasing.record','purchasing.manage',
      'finance.view','finance.manage','analytics.view','ai_analyst.view','team.manage'
    ) then
      raise exception 'An invalid permission was supplied' using errcode = '22023';
    end if;

    if v_actor = 'manager' and (v_item.key = 'team.manage' or not exists (
      select 1 from public.team_manager_delegatable_permissions delegation
      where delegation.business_id = p_business_id
        and delegation.permission_key = v_item.key
        and delegation.enabled
    )) then
      raise exception 'The owner has not authorised you to change this permission' using errcode = '42501';
    end if;

    if v_item.value = 'null'::jsonb then
      delete from public.team_member_permission_overrides
      where business_id = p_business_id
        and user_id = p_user_id
        and permission_key = v_item.key;
    elsif jsonb_typeof(v_item.value) = 'boolean' then
      insert into public.team_member_permission_overrides(business_id,user_id,permission_key,allowed,updated_by)
      values(p_business_id,p_user_id,v_item.key,(v_item.value = 'true'::jsonb),(select auth.uid()))
      on conflict(business_id,user_id,permission_key) do update
        set allowed = excluded.allowed, updated_by = excluded.updated_by, updated_at = now();
    else
      raise exception 'Permission values must be true, false, or null' using errcode = '22023';
    end if;
  end loop;

  return public.get_team_member_permissions(p_business_id,p_user_id);
end;
$$;
