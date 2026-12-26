-- Keep the receipt marker active through record_purchase()'s stock update.
-- Clear it only after the linked purchasing inventory movement is valued.

create or replace function private.mark_received_cost_known()
returns trigger
language plpgsql
security definer
set search_path = ''
as $basis$
begin
  perform set_config('basis.purchase_cost_update', 'on', true);
  perform set_config('basis.internal_cost_update', 'on', true);

  update public.products
  set cost_price = new.unit_cost,
      cost_source = 'purchasing'
  where id = new.product_id
    and business_id = new.business_id;

  perform set_config('basis.internal_cost_update', 'off', true);
  return new;
end;
$basis$;

create or replace function private.rebuild_product_weighted_average_after_movement()
returns trigger
language plpgsql
security definer
set search_path = ''
as $basis$
declare
  v_unit_cost numeric(19,4);
  v_cost_source public.product_cost_source;
begin
  perform private.rebuild_product_weighted_average(new.product_id);

  if new.source_type::text = 'sales' and new.source_reference is not null then
    select movement.unit_cost_snapshot, movement.cost_source_snapshot
      into v_unit_cost, v_cost_source
    from public.inventory_movements movement
    where movement.id = new.id;

    update public.sale_items
    set estimated_unit_cost_basis = v_unit_cost,
        estimated_cost_source = case
          when v_unit_cost is null then null else v_cost_source
        end
    where sale_id = new.source_reference
      and product_id = new.product_id
      and business_id = new.business_id;
  end if;

  if new.source_type::text = 'purchasing' then
    perform set_config('basis.purchase_cost_update', 'off', true);
  end if;

  return new;
end;
$basis$;

revoke all on function private.mark_received_cost_known()
  from public, anon, authenticated;
revoke all on function private.rebuild_product_weighted_average_after_movement()
  from public, anon, authenticated;
