-- Resolve expense audit actors to their profile name and role in this business.
-- Profiles are intentionally self-readable only, so this SECURITY DEFINER RPC
-- performs the lookup after enforcing the caller's existing Finance access.
create or replace function public.get_expense_audit(
  p_business_id uuid,
  p_expense_id uuid
)
returns table (
  action public.expense_audit_action,
  actor_name text,
  actor_role text,
  changed_at timestamptz,
  before_data jsonb,
  after_data jsonb
)
language plpgsql
stable
security definer
set search_path = ''
as $basis$
begin
  if (select auth.uid()) is null
    or not private.has_finance_access(p_business_id)
  then
    raise exception 'Finance access is required for this workspace'
      using errcode = '42501';
  end if;

  if not exists (
    select 1
    from public.expenses expense
    where expense.business_id = p_business_id
      and expense.id = p_expense_id
  ) then
    raise exception 'Expense is unavailable'
      using errcode = '22023';
  end if;

  return query
  select
    audit.action,
    coalesce(nullif(btrim(profile.display_name), ''), 'Unknown member'),
    coalesce(initcap(member.role::text), 'Former member'),
    audit.changed_at,
    audit.before_data,
    audit.after_data
  from public.expense_audit audit
  left join public.profiles profile
    on profile.id = audit.actor_user_id
  left join public.business_members member
    on member.business_id = audit.business_id
   and member.user_id = audit.actor_user_id
  where audit.business_id = p_business_id
    and audit.expense_id = p_expense_id
  order by audit.changed_at asc, audit.id asc;
end;
$basis$;

revoke all on function public.get_expense_audit(uuid, uuid) from public, anon;
grant execute on function public.get_expense_audit(uuid, uuid) to authenticated;

comment on function public.get_expense_audit(uuid, uuid) is
  'Returns expense audit history with actor display names and current business roles, enforcing Finance access.';
