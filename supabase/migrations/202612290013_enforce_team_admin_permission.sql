do $$
declare v_def text; v_old text; v_new text;
begin
  v_def := pg_get_functiondef('private.require_team_admin(uuid)'::regprocedure);
  v_old := '  return v_role;';
  v_new := '  if not private.has_business_permission(p_business_id, ''team.manage'') then raise exception ''Team administration permission is required'' using errcode = ''42501''; end if;' || chr(10) || v_old;
  if position(v_old in v_def)=0 then raise exception 'Could not safely locate Team administration return guard'; end if;
  execute replace(v_def,v_old,v_new);

  v_def := pg_get_functiondef('public.set_team_member_permissions(uuid,uuid,jsonb)'::regprocedure);
  v_old := '''finance.view'',''finance.manage'',''analytics.view''';
  v_new := '''finance.view'',''finance.manage'',''analytics.view'',''team.manage''';
  if position(v_old in v_def)=0 then raise exception 'Could not safely locate Team permission key validation'; end if;
  v_def := replace(v_def,v_old,v_new);
  v_old := '    if v_actor=''manager'' and not exists(select 1 from public.team_manager_delegatable_permissions d where d.business_id=p_business_id and d.permission_key=v_item.key and d.enabled) then';
  v_new := '    if v_actor=''manager'' and (v_item.key=''team.manage'' or not exists(select 1 from public.team_manager_delegatable_permissions d where d.business_id=p_business_id and d.permission_key=v_item.key and d.enabled)) then';
  if position(v_old in v_def)=0 then raise exception 'Could not safely locate manager delegation guard'; end if;
  execute replace(v_def,v_old,v_new);
end;
$$;