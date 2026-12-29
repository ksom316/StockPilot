-- Optional modules must remain disabled for every role, including owners and
-- members with explicit permission overrides. Inventory and products are core.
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
  if p_business_id is null or p_user_id is null then
    return false;
  end if;

  select member.role
  into v_role
  from public.business_members as member
  where member.business_id = p_business_id
    and member.user_id = p_user_id
    and member.status = 'active';

  if v_role is null then
    return false;
  end if;

  if p_permission_key not in (
    'products.view','products.manage','inventory.view','inventory.adjust',
    'sales.view','sales.record','customers.view','customers.create','customers.manage',
    'purchasing.view','purchasing.record','purchasing.manage',
    'finance.view','finance.manage','analytics.view','ai_analyst.view','team.manage'
  ) then
    return false;
  end if;

  -- Resolve and enforce the optional module before owner bypasses or overrides.
  -- Products and inventory are core features and intentionally have no module gate.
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

  if v_module is not null and not exists (
    select 1
    from public.business_modules as module
    where module.business_id = p_business_id
      and module.module::text = v_module
      and module.enabled
  ) then
    return false;
  end if;

  if v_role = 'owner' then
    return true;
  end if;

  select permission_override.allowed
  into v_allowed
  from public.team_member_permission_overrides as permission_override
  where permission_override.business_id = p_business_id
    and permission_override.user_id = p_user_id
    and permission_override.permission_key = p_permission_key;

  if found then
    return v_allowed;
  end if;

  return private.default_business_permission(v_role, p_permission_key);
end;
$$;

revoke all on function private.has_business_permission(uuid,text,uuid) from public, anon, authenticated;
grant execute on function private.has_business_permission(uuid,text,uuid) to authenticated;
