-- Keep the member-permission RPC response aligned with the frontend contract.
-- The previous migration returned the permission array implicitly and omitted
-- the response envelope and manager-delegatable keys expected by the UI.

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
