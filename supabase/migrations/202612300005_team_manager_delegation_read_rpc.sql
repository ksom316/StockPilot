create or replace function public.get_team_manager_delegatable_permissions(p_business_id uuid)
returns text[] language plpgsql stable security definer set search_path = '' as $$
declare v_role public.business_role;
begin
  v_role := private.require_team_admin(p_business_id);
  if v_role <> 'owner' then raise exception 'Only the owner can view manager delegation settings' using errcode='42501'; end if;
  return coalesce((select array_agg(permission_key order by permission_key)
    from public.team_manager_delegatable_permissions where business_id=p_business_id and enabled),array[]::text[]);
end;
$$;
revoke all on function public.get_team_manager_delegatable_permissions(uuid) from public,anon;
grant execute on function public.get_team_manager_delegatable_permissions(uuid) to authenticated;