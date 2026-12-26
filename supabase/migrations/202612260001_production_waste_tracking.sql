-- Record total output and production losses separately.
-- Only good output is added to finished-product inventory.

alter table public.production_batches
  add column total_portions_produced numeric(18,3),
  add column wasted_portions numeric(18,3) not null default 0;

update public.production_batches
set total_portions_produced = portions_produced
where total_portions_produced is null;

-- Private trigger fills the new columns for inserts made by the legacy RPC.
create schema if not exists private;
create or replace function private.set_production_output_defaults()
returns trigger
language plpgsql
set search_path = ''
as $basis$
begin
  if new.total_portions_produced is null then
    new.total_portions_produced := new.portions_produced;
  end if;
  if new.wasted_portions is null then
    new.wasted_portions := 0;
  end if;
  return new;
end;
$basis$;

create trigger production_batches_output_defaults
before insert on public.production_batches
for each row execute function private.set_production_output_defaults();

alter table public.production_batches
  alter column total_portions_produced set not null,
  add constraint production_batches_output_breakdown_check
    check (total_portions_produced > 0 and wasted_portions >= 0
      and portions_produced > 0
      and total_portions_produced = portions_produced + wasted_portions);

-- This side table makes retries compare the complete output breakdown,
-- including waste, rather than only the good quantity checked by the legacy RPC.
create table public.production_batch_output_details (
  batch_id uuid primary key references public.production_batches(id) on delete cascade,
  total_portions_produced numeric(18,3) not null check (total_portions_produced > 0),
  wasted_portions numeric(18,3) not null check (wasted_portions >= 0)
);
alter table public.production_batch_output_details enable row level security;
revoke all on public.production_batch_output_details from public, anon, authenticated;

create or replace function public.record_production_with_waste(
  p_recipe_id uuid, p_total_portions numeric, p_wasted_portions numeric,
  p_ingredients jsonb, p_notes text, p_request_id uuid
) returns uuid
language plpgsql security definer set search_path = ''
as $basis$
declare
  v_good numeric(18,3);
  v_batch_id uuid;
  v_saved_total numeric(18,3);
  v_saved_waste numeric(18,3);
begin
  if p_total_portions is null or p_wasted_portions is null
    or p_total_portions <= 0 or p_wasted_portions < 0
    or p_total_portions <> round(p_total_portions, 3)
    or p_wasted_portions <> round(p_wasted_portions, 3)
    or p_wasted_portions >= p_total_portions then
    raise exception 'Enter valid total output and waste; good output must be greater than zero'
      using errcode = '22023';
  end if;
  v_good := p_total_portions - p_wasted_portions;
  v_batch_id := public.record_production(p_recipe_id, v_good, p_ingredients, p_notes, p_request_id);

  insert into public.production_batch_output_details(batch_id,total_portions_produced,wasted_portions)
  values (v_batch_id,p_total_portions,p_wasted_portions)
  on conflict (batch_id) do nothing;

  select total_portions_produced,wasted_portions
    into v_saved_total,v_saved_waste
  from public.production_batch_output_details where batch_id=v_batch_id;
  if v_saved_total <> p_total_portions or v_saved_waste <> p_wasted_portions then
    raise exception 'This request key was already used for different production output'
      using errcode = '23505';
  end if;

  update public.production_batches
  set total_portions_produced=p_total_portions,wasted_portions=p_wasted_portions
  where id=v_batch_id;
  return v_batch_id;
end;
$basis$;

revoke all on function public.record_production_with_waste(uuid,numeric,numeric,jsonb,text,uuid)
  from public, anon, authenticated;
grant execute on function public.record_production_with_waste(uuid,numeric,numeric,jsonb,text,uuid)
  to authenticated;