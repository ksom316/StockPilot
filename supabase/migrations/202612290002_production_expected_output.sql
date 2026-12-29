-- Record the planned output separately from actual total, good, and wasted output.

alter table public.production_batches
  add column expected_portions numeric(18,3)
  check (expected_portions is null or expected_portions > 0);

create or replace function public.record_production_with_waste(
  p_recipe_id uuid,
  p_expected_portions numeric,
  p_total_portions numeric,
  p_wasted_portions numeric,
  p_ingredients jsonb,
  p_notes text,
  p_request_id uuid
) returns uuid
language plpgsql
security definer
set search_path = ''
as $basis$
declare
  v_batch_id uuid;
  v_saved_expected numeric(18,3);
begin
  if p_expected_portions is null
    or p_expected_portions <= 0
    or p_expected_portions <> round(p_expected_portions, 3) then
    raise exception 'Enter a valid expected output quantity'
      using errcode = '22023';
  end if;

  v_batch_id := public.record_production_with_waste(
    p_recipe_id,
    p_total_portions,
    p_wasted_portions,
    p_ingredients,
    p_notes,
    p_request_id
  );

  update public.production_batches
  set expected_portions = coalesce(expected_portions, p_expected_portions)
  where id = v_batch_id
  returning expected_portions into v_saved_expected;

  if v_saved_expected <> p_expected_portions then
    raise exception 'This request key was already used for a different expected output'
      using errcode = '23505';
  end if;

  return v_batch_id;
end;
$basis$;

revoke all on function public.record_production_with_waste(uuid,numeric,numeric,numeric,jsonb,text,uuid)
  from public, anon, authenticated;
grant execute on function public.record_production_with_waste(uuid,numeric,numeric,numeric,jsonb,text,uuid)
  to authenticated;
