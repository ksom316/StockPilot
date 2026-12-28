-- Resolve record actor IDs to a profile name and their role in this business.
-- The caller must be an active business member. Returned IDs must also belong
-- to records in that same business, preventing arbitrary profile lookups.
create or replace function public.get_business_actor_labels(
  p_business_id uuid,
  p_user_ids uuid[]
)
returns table (user_id uuid, actor_label text)
language plpgsql
stable
security definer
set search_path = ''
as $basis$
begin
  if (select auth.uid()) is null
    or not private.is_active_business_member(p_business_id)
  then
    raise exception 'Active business membership is required'
      using errcode = '42501';
  end if;

  return query
  select requested.user_id,
    coalesce(nullif(btrim(profile.display_name), ''), 'Unknown member')
      || ' · ' || coalesce(initcap(member.role::text), 'Former member')
  from (select distinct unnest(coalesce(p_user_ids, array[]::uuid[])) as user_id) requested
  join public.profiles profile on profile.id = requested.user_id
  left join public.business_members member
    on member.business_id = p_business_id
   and member.user_id = requested.user_id
   and member.status = 'active'
  where exists (
    select 1 from public.inventory_movements movement
    where movement.business_id = p_business_id and movement.actor_user_id = requested.user_id
    union all
    select 1 from public.purchases purchase
    where purchase.business_id = p_business_id and purchase.created_by = requested.user_id
    union all
    select 1 from public.sales sale
    where sale.business_id = p_business_id and sale.created_by = requested.user_id
    union all
    select 1 from public.expenses expense
    where expense.business_id = p_business_id
      and requested.user_id in (expense.created_by, expense.updated_by, expense.voided_by)
  );
end;
$basis$;

revoke all on function public.get_business_actor_labels(uuid, uuid[]) from public, anon;
grant execute on function public.get_business_actor_labels(uuid, uuid[]) to authenticated;

comment on function public.get_business_actor_labels(uuid, uuid[]) is
  'Returns profile names and business roles for actors attached to records in the caller’s active business.';
