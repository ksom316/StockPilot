begin;

create extension if not exists pgtap with schema extensions;
select no_plan();

insert into auth.users (id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
values
  ('00000000-0000-0000-0000-000000002901', 'authenticated', 'authenticated', 'costing-owner@basis.test', '', now(), '{"provider":"email","providers":["email"]}', '{"display_name":"Costing Owner"}', now(), now());

insert into public.businesses (id, name, currency, owner_user_id)
values ('10000000-0000-0000-0000-000000002901', 'Weighted Average Test', 'GHS', '00000000-0000-0000-0000-000000002901');

update public.business_modules
set enabled = true
where business_id = '10000000-0000-0000-0000-000000002901'
  and module in ('sales', 'purchasing', 'production');

insert into public.products (id, business_id, name, sku, cost_price, selling_price)
values ('30000000-0000-0000-0000-000000002901', '10000000-0000-0000-0000-000000002901', 'Costing Test Item', 'COST-AVG', 10, 30);

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000002901","role":"authenticated"}', true);
select lives_ok(
  $test$ update public.products set cost_price = 11 where id = '30000000-0000-0000-0000-000000002901' $test$,
  'owner can edit the product cost'
);
select lives_ok(
  $test$ update public.products set cost_price = 10 where id = '30000000-0000-0000-0000-000000002901' $test$,
  'owner can establish the intended manual opening unit cost'
);

select lives_ok(
  $test$ select public.record_inventory_movement('30000000-0000-0000-0000-000000002901', 'stock_in', 10, 'Opening known stock') $test$,
  'known-cost opening stock can be recorded'
);

select is(
  (select cost_price from public.products where id = '30000000-0000-0000-0000-000000002901'),
  10.0000::numeric,
  'opening stock retains its known unit cost'
);

select lives_ok(
  $test$ select public.record_purchase('[{"product_id":"30000000-0000-0000-0000-000000002901","quantity":"10","unit_cost":"20"}]', '40000000-0000-0000-0000-000000002901') $test$,
  'a second receipt can be recorded at a different cost'
);

reset role;

select is(
  (select current_quantity from public.products where id = '30000000-0000-0000-0000-000000002901'),
  20.000::numeric,
  'receipt increases stock'
);
select is(
  (select cost_price from public.products where id = '30000000-0000-0000-0000-000000002901'),
  15.0000::numeric,
  'purchase receipt blends with existing stock using weighted average, not latest cost'
);
select is(
  (select total_cost_snapshot from public.inventory_movements
   where source_type = 'purchasing' and product_id = '30000000-0000-0000-0000-000000002901'),
  200.0000::numeric,
  'purchase movement retains the incoming receipt value'
);

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000002901","role":"authenticated"}', true);
select lives_ok(
  $test$ select public.record_sale('[{"product_id":"30000000-0000-0000-0000-000000002901","quantity":"5","unit_price":"30"}]') $test$,
  'sale can be recorded against weighted-average stock'
);
reset role;

select is(
  (select estimated_unit_cost_basis from public.sale_items
   where product_id = '30000000-0000-0000-0000-000000002901'),
  15.0000::numeric,
  'sale snapshots the weighted-average unit cost at the time of sale'
);
select is(
  (select cost_price from public.products where id = '30000000-0000-0000-0000-000000002901'),
  15.0000::numeric,
  'selling stock does not change the remaining unit average'
);

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000002901","role":"authenticated"}', true);
select lives_ok(
  $test$ select public.record_purchase('[{"product_id":"30000000-0000-0000-0000-000000002901","quantity":"10","unit_cost":"30"}]', '40000000-0000-0000-0000-000000002902') $test$,
  'a later receipt at a third cost can be recorded'
);
reset role;

select is(
  (select cost_price from public.products where id = '30000000-0000-0000-0000-000000002901'),
  21.0000::numeric,
  'later receipt recalculates the remaining stock average'
);
select is(
  (select estimated_unit_cost_basis from public.sale_items
   where product_id = '30000000-0000-0000-0000-000000002901'),
  15.0000::numeric,
  'later receipt does not rewrite the earlier sale cost snapshot'
);

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000002901","role":"authenticated"}', true);
select lives_ok(
  $test$ select public.record_inventory_movement('30000000-0000-0000-0000-000000002901', 'damaged', 2, 'Damaged stock') $test$,
  'damaged stock can be removed'
);
reset role;

select is(
  (select current_quantity from public.products where id = '30000000-0000-0000-0000-000000002901'),
  23.000::numeric,
  'damaged stock reduces the available quantity'
);
select is(
  (select total_cost_snapshot from public.inventory_movements
   where product_id = '30000000-0000-0000-0000-000000002901'
     and movement_type = 'damaged'
   order by costing_sequence desc limit 1),
  42.0000::numeric,
  'damaged stock is valued at the current weighted-average cost'
);

-- Production stock-in is valued using the actual material snapshots and good output,
-- so production waste is absorbed by the units that can be sold.
insert into public.products (id, business_id, name, sku, base_unit, purchase_unit, purchase_conversion_quantity, cost_price, selling_price)
values
  ('30000000-0000-0000-0000-000000002902', '10000000-0000-0000-0000-000000002901', 'Production Material', 'COST-MAT', 'unit', 'unit', 1, 5, 0),
  ('30000000-0000-0000-0000-000000002903', '10000000-0000-0000-0000-000000002901', 'Produced Item', 'COST-PROD', 'unit', 'unit', 1, 0, 25);

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000002901","role":"authenticated"}', true);
select lives_ok(
  $test$ update public.products set cost_price = 4 where id = '30000000-0000-0000-0000-000000002902' $test$,
  'production material cost can be edited'
);
select lives_ok(
  $test$ update public.products set cost_price = 5 where id = '30000000-0000-0000-0000-000000002902' $test$,
  'production material can be assigned a known manual cost'
);
select lives_ok(
  $test$ select public.record_inventory_movement('30000000-0000-0000-0000-000000002902', 'stock_in', 100, 'Production material stock') $test$,
  'production material stock can be added'
);
select set_config('test.costing_recipe_id', public.save_recipe(
  '30000000-0000-0000-0000-000000002903',
  'estimate',
  '[{"ingredient_product_id":"30000000-0000-0000-0000-000000002902","quantity_per_serving":2}]'::jsonb
)::text, true);
select lives_ok(
  $test$ select public.record_production_with_waste(
    current_setting('test.costing_recipe_id')::uuid,
    12, 2,
    '[{"ingredient_product_id":"30000000-0000-0000-0000-000000002902","quantity_used":20}]'::jsonb,
    'Weighted average production test',
    '50000000-0000-0000-0000-000000002901'
  ) $test$,
  'production batch with waste can be recorded'
);
reset role;

select is(
  (select current_quantity from public.products where id = '30000000-0000-0000-0000-000000002903'),
  10.000::numeric,
  'only good production units enter finished inventory'
);
select is(
  (select cost_price from public.products where id = '30000000-0000-0000-0000-000000002903'),
  10.0000::numeric,
  'finished inventory uses actual material cost divided by good units, absorbing waste'
);
select is(
  (select total_cost_snapshot from public.inventory_movements
   where product_id = '30000000-0000-0000-0000-000000002903'
     and source_type = 'production'
   order by costing_sequence desc limit 1),
  100.0000::numeric,
  'production movement snapshots the full batch value'
);

select * from finish();
rollback;
