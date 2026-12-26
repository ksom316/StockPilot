-- End the receipt-cost marker immediately after the protected product update.
-- The marker is only needed while cost_price is updated, not for the rest
-- of the surrounding transaction.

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
  perform set_config('basis.purchase_cost_update', 'off', true);
  return new;
end;
$basis$;

revoke all on function private.mark_received_cost_known()
  from public, anon, authenticated;
