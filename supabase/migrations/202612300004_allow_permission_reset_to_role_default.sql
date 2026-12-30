create or replace function public.set_team_member_permissions(p_business_id uuid,p_user_id uuid,p_permissions jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_actor public.business_role; v_target public.business_role; v_item record;
begin
  if p_permissions is null or jsonb_typeof(p_permissions)<>'object' then raise exception 'Permissions must be an object of permission keys and boolean values' using errcode='22023'; end if;
  v_actor:=private.require_team_admin(p_business_id);
  select role into v_target from public.business_members where business_id=p_business_id and user_id=p_user_id and status='active' for update;
  if v_target is null or v_target='owner' or p_user_id=(select auth.uid()) then raise exception 'This team member cannot be changed' using errcode='42501'; end if;
  if v_actor='manager' and v_target not in ('employee','cashier') then raise exception 'Managers may change permissions only for employees and cashiers' using errcode='42501'; end if;
  for v_item in select key,value from jsonb_each(p_permissions) loop
    if v_item.key not in ('products.view','products.manage','inventory.view','inventory.adjust','sales.view','sales.record','customers.view','customers.create','customers.manage','purchasing.view','purchasing.manage','finance.view','finance.manage','analytics.view')
      or (jsonb_typeof(v_item.value)<>'boolean' and jsonb_typeof(v_item.value)<>'null') then
      raise exception 'An invalid permission was supplied' using errcode='22023';
    end if;
    if v_actor='manager' and not exists(select 1 from public.team_manager_delegatable_permissions d where d.business_id=p_business_id and d.permission_key=v_item.key and d.enabled) then
      raise exception 'The owner has not authorised you to change this permission' using errcode='42501'; end if;
    if jsonb_typeof(v_item.value)='null' then
      delete from public.team_member_permission_overrides where business_id=p_business_id and user_id=p_user_id and permission_key=v_item.key;
    else
      insert into public.team_member_permission_overrides(business_id,user_id,permission_key,allowed,updated_by)
      values(p_business_id,p_user_id,v_item.key,(v_item.value='true'),(select auth.uid()))
      on conflict(business_id,user_id,permission_key) do update set allowed=excluded.allowed,updated_by=excluded.updated_by,updated_at=now();
    end if;
  end loop;
  return public.get_team_member_permissions(p_business_id,p_user_id);
end;
$$;