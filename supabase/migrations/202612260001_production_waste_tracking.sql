-- Record total output and production losses separately.
-- portions_produced remains the good, sellable quantity added to inventory.

alter table public.production_batches
  add column total_portions_produced numeric(18,3),
  add column wasted_portions numeric(18,3) not null default 0;

-- Existing production records had no loss tracking, so preserve their known
-- output as good output and backfill total output to the same quantity.
update public.production_batches
set total_portions_produced = portions_produced
where total_portions_produced is null;

-- The legacy record_production RPC inserts the original columns only.
-- Populate the new breakdown for those inserts before NOT NULL/check constraints
-- are evaluated, then let the wrapper replace it with the submitted breakdown.
create or replace function private.set_production_output_defaults()
returns trigger
language plpgsql
set search_path = ''
as $
begin
  if new.total_portions_produced is null then
    new.total_portions_produced := new.portions_produced;
  end if;
  if new.wasted_portions is null then
    new.wasted_portions := 0;
  end if;
  return new;
end;
$;

create trigger production_batches_output_defaults
before insert on public.production_batches
for each row execute function private.set_production_output_defaults();

alter table public.production_batches
  alter column total_portions_produced set not null,
  add constraint production_batches_output_breakdown_check
    check (
      total_portions_produced > 0
      and wasted_portions >= 0
      and portions_produced > 0
      and total_portions_produced = portions_produced + wasted_portions
    );

create or replace function public.record_production_with_waste(
  p_recipe_id uuid,
  p_total_portions numeric,
  p_wasted_portions numeric,
  p_ingredients jsonb,
  p_notes text,
  p_request_id uuid
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  good_portions numeric(18,3);
  batch_id uuid;
  saved_total numeric(18,3);
  saved_waste numeric(18,3);
begin
  if p_total_portions is null
    or p_wasted_portions is null
    or p_total_portions <= 0
    or p_wasted_portions < 0
    or p_total_portions <> round(p_total_portions, 3)
    or p_wasted_portions <> round(p_wasted_portions, 3)
    or p_wasted_portions >= p_total_portions
  then
    raise exception 'Enter valid total output and waste; good output must be greater than zero'
      using errcode = '22023';
  end if;

  good_portions := p_total_portions - p_wasted_portions;

  -- The existing, security-definer RPC validates membership, module access,
  -- recipe ingredients, request idempotency, and stock. It adds only this
  -- good quantity to finished-product inventory.
  batch_id := public.record_production(
    p_recipe_id,
    good_portions,
    p_ingredients,
    p_notes,
    p_request_id
  );

  select total_portions_produced, wasted_portions
    into saved_total, saved_waste
  from public.production_batches
  where id = batch_id
  for update;

  -- A newly-created row initially has the legacy-compatible default
  -- (total = good output, waste = 0). Store the submitted breakdown once.
  if saved_total = good_portions and saved_waste = 0 then
    update public.production_batches
    set total_portions_produced = p_total_portions,
        wasted_portions = p_wasted_portions
    where id = batch_id;
  elsif saved_total <> p_total_portions or saved_waste <> p_wasted_portions then
    raise exception 'This request key was already used for different production output'
      using errcode = '23505';
  end if;

  return batch_id;
end;
$$;

revoke all on function public.record_production_with_waste(uuid,numeric,numeric,jsonb,text,uuid)
  from public, anon, authenticated;
grant execute on function public.record_production_with_waste(uuid,numeric,numeric,jsonb,text,uuid)
  to authenticated;
