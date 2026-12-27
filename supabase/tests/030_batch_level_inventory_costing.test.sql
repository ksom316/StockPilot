begin;

create extension if not exists pgtap with schema extensions;
select no_plan();

insert into auth.users (id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
values ('00000000-0000-0000-0000-000000002930', 'authenticated', 'authenticated', 'batch-cost-owner@basis.test', '', now(), '{"provider":"email","providers":["email"]}', '{"display_name":"Batch Cost Owner"}', now(), now());

insert into public.businesses (id, name, currency, owner_user_id)
values ('10000000-0000-0000-0000-000000002930', 'Batch Cost Test', 'GHS', '00000000-0000-0000-0000-000000002930');

update public.business_modules
set enabled = true
where business_id = '10000000-0000-0000-0000-000000002930'
  and module in ('sales', 'purchasing');

insert into public.products (
  id, business_id, name, sku, base_unit, purchase_unit,
  purchase_conversion_quantity, cost_price, cost_source, selling_price, batch_tracked
) values
  ('30000000-0000-0000-0000-000000002930', '10000000-0000-0000-0000-000000002930',
   'Batch Tracked Goods', 'BATCH-GOODS', 'unit', 'unit', 1, 10, 'manual', 30, true),
  ('30000000-0000-0000-0000-000000002931', '10000000-0000-0000-0000-000000002930',
   'Standard Goods', 'STANDARD-GOODS', 'unit', 'unit', 1, 5, 'manual', 15, false);

-- Seed an initial tracked lot and ordinary inventory using the normal stock boundary.
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select public.record_inventory_movement(
  '30000000-0000-0000-0000-000000002930', 'stock_in', 10,
  'Opening tracked stock', 'system', '40000000-0000-0000-0000-000000002930'
);
select public.record_inventory_movement(
  '30000000-0000-0000-0000-000000002931', 'stock_in', 10,
  'Standard stock', 'system', '40000000-0000-0000-0000-000000002931'
);
reset role;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000002930","role":"authenticated"}', true);

select lives_ok(
  $$ select public.record_purchase(
    '[{"product_id":"30000000-0000-0000-0000-000000002930","quantity":"10","unit_cost":"20"}]',
    '50000000-0000-0000-0000-000000002930'
  ) $$,
  'a tracked finished product can receive a separate purchase lot'
);

select throws_ok(
  $$ select public.record_sale('[{"product_id":"30000000-0000-0000-0000-000000002930","quantity":"1","unit_price":"30"}]') $$,
  '22023',
  'This sale contains batch-tracked products. Use the batch-aware sales operation.',
  'the legacy sale boundary cannot bypass batch allocation'
);

select is(
  (select count(*) from public.inventory_batches
   where business_id = '10000000-0000-0000-0000-000000002930'
     and product_id = '30000000-0000-0000-0000-000000002930'),
  2::bigint,
  'opening stock and purchase receipt are separate batches'
);

select set_config(
  'test.opening_batch',
  (select id::text from public.inventory_batches
   where product_id = '30000000-0000-0000-0000-000000002930'
     and source_type = 'system'),
  true
);
select set_config(
  'test.purchase_batch',
  (select id::text from public.inventory_batches
   where product_id = '30000000-0000-0000-0000-000000002930'
     and source_type = 'purchasing'),
  true
);

select lives_ok(
  format(
    'select public.record_sale_with_batches(
      %L::jsonb, null, null, ''walk_in'', ''cash''
    )',
    jsonb_build_array(jsonb_build_object(
      'product_id', '30000000-0000-0000-0000-000000002930',
      'quantity', '12',
      'unit_price', '30',
      'batch_allocations', jsonb_build_array(
        jsonb_build_object('batch_id', current_setting('test.opening_batch'), 'quantity', '4'),
        jsonb_build_object('batch_id', current_setting('test.purchase_batch'), 'quantity', '8')
      )
    ))::text
  ),
  'one sale can split its quantity across two selected batches'
);

reset role;

select is(
  (select remaining_quantity from public.inventory_batches where id = current_setting('test.opening_batch')::uuid),
  6.000::numeric,
  'the selected opening lot is reduced by its allocated quantity'
);
select is(
  (select remaining_quantity from public.inventory_batches where id = current_setting('test.purchase_batch')::uuid),
  2.000::numeric,
  'the selected purchase lot is reduced by its allocated quantity'
);
select is(
  (select current_quantity from public.products where id = '30000000-0000-0000-0000-000000002930'),
  8.000::numeric,
  'product inventory quantity still shows the combined remaining stock'
);
select is(
  (select cost_price from public.products where id = '30000000-0000-0000-0000-000000002930'),
  12.5000::numeric,
  'the displayed product cost is recalculated from the remaining batches'
);
select is(
  (select estimated_unit_cost_basis from public.sale_items
   where product_id = '30000000-0000-0000-0000-000000002930'),
  16.6667::numeric,
  'the sale snapshots the actual blended cost of the batches selected'
);
select is(
  (select sum(total_cost_snapshot) from public.sale_item_batch_allocations
   where product_id = '30000000-0000-0000-0000-000000002930'),
  200.0000::numeric,
  'the sale allocation snapshots the selected batches total cost'
);
select is(
  (select sum(profit_snapshot) from public.sale_item_batch_allocations
   where product_id = '30000000-0000-0000-0000-000000002930'),
  160.0000::numeric,
  'profit is calculated from the actual selected batch costs'
);

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000002930","role":"authenticated"}', true);
select throws_ok(
  format(
    'select public.record_sale_with_batches(
      %L::jsonb, null, null, ''walk_in'', ''cash''
    )',
    jsonb_build_array(jsonb_build_object(
      'product_id', '30000000-0000-0000-0000-000000002930',
      'quantity', '3',
      'unit_price', '30',
      'batch_allocations', jsonb_build_array(
        jsonb_build_object('batch_id', current_setting('test.opening_batch'), 'quantity', '2'),
        jsonb_build_object('batch_id', current_setting('test.purchase_batch'), 'quantity', '1')
      )
    ))::text
  ),
  '23514',
  'A selected batch no longer has enough stock. Review the batch quantities.',
  'a sale cannot allocate more than a batch has remaining'
);
reset role;

select is(
  (select current_quantity from public.products where id = '30000000-0000-0000-0000-000000002930'),
  8.000::numeric,
  'a failed batch allocation rolls back the sale stock deduction'
);

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000002930","role":"authenticated"}', true);
select lives_ok(
  $$ select public.record_sale('[{"product_id":"30000000-0000-0000-0000-000000002931","quantity":"2","unit_price":"15"}]') $$,
  'ordinary products continue using the standard sale and weighted-average path'
);
reset role;

select is(
  (select current_quantity from public.products where id = '30000000-0000-0000-0000-000000002931'),
  8.000::numeric,
  'ordinary product inventory still decreases normally'
);

select * from finish();
rollback;
