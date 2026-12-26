-- The purchase-item trigger marks receipt-driven product updates so they are
-- not mistaken for manual cost edits. Clear that marker after the matching
-- inventory movement has been valued, rather than leaking it to the rest of
-- the surrounding transaction.

create or replace function private.rebuild_product_weighted_average_after_movement()
returns trigger
language plpgsql
security definer
set search_path = ''
as $basis$
declare
  v_unit_cost numeric(19,4);
  v_cost_source public.product_cost_source;
  v_previous_purchase_setting text := current_setting('basis.purchase_cost_update', true);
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

  -- mark_received_cost_known() sets this immediately before record_purchase()
  -- updates the product quantity/cost. The purchase movement is the matching
  -- end of that operation, so restore the prior transaction-local setting now.
  if new.source_type::text = 'purchasing' then
    perform set_config(
      'basis.purchase_cost_update',
      coalesce(v_previous_purchase_setting, 'off'),
      true
    );
  end if;

  return new;
end;
$basis$;
