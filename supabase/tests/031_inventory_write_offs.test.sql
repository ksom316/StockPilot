begin;

create extension if not exists pgtap with schema extensions;
select no_plan();

insert into auth.users (id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
values ('00000000-0000-0000-0000-000000003100', 'authenticated', 'authenticated', 'writeoff-owner@basis.test', '', now(), '{"provider":"email","providers":["email"]}', '{"display_name":"Write-off Owner"}', now(), now());

insert into public.businesses (id, name, currency, owner_user_id)
values ('10000000-0000-0000-0000-000000003100', 'Write-off Test', 'GHS', '00000000-0000-0000-0000-000000003100');

insert into public.products (
  id, business_id, name, sku, base_unit, purchase_unit,
  purchase_conversion_quantity, cost_price, cost_source, selling_price, batch_tracked
) values
  ('30000000-0000-0000-0000-000000003100', '10000000-0000-0000-0000-000000003100',
   'Tracked Goods', 'WRITE-TRACKED', 'piece', 'piece', 1, 10, 'manual', 20, true),
  ('30000000-0000-0000-0000-000000003101', '10000000-0000-0000-0000-000000003100',
   'Standard Goods', 'WRITE-STANDARD', 'piece', 'piece', 1, 5, 'manual', 15, false);

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select public.record_inventory_movement(
  '30000000-0000-0000-0000-000000003100', 'stock_in', 5,
  'First lot', 'manual', '40000000-0000-0000-0000-000000003100'
);
select public.record_inventory_movement(
  '30000000-0000-0000-0000-000000003100', 'stock_in', 5,
  'Second lot', 'manual', '40000000-0000-0000-0000-000000003101'
);
select public.record_inventory_movement(
  '30000000-0000-0000-0000-000000003101', 'stock_in', 10,
  'Standard stock', 'manual', '40000000-0000-0000-0000-000000003102'
);
reset role;

select set_config('test.writeoff_batch_a', (
  select id::text from public.inventory_batches
  where product_id = '30000000-0000-0000-0000-000000003100'
    and source_reference = '40000000-0000-0000-0000-000000003100'
), true);
select set_config('test.writeoff_batch_b', (
  select id::text from public.inventory_batches
  where product_id = '30000000-0000-0000-0000-000000003100'
    and source_reference = '40000000-0000-0000-0000-000000003101'
), true);

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000003100","role":"authenticated"}', true);

select throws_ok(
  $$ select public.record_inventory_write_off(
    '30000000-0000-0000-0000-000000003100', 5, 'spoiled', null,
    '[{"batch_id":"00000000-0000-0000-0000-000000003100","quantity":"2"}]'::jsonb,
    '50000000-0000-0000-0000-000000003100'
  ) $$,
  '23514',
  'A selected batch does not have enough stock. Refresh and review the quantities.',
  'a write-off cannot allocate stock from an unrelated batch'
);

select throws_ok(
  format(
    'select public.record_inventory_write_off(
      %L, 5, %L, null, %L::jsonb, %L
    )',
    '30000000-0000-0000-0000-000000003100',
    'spoiled',
    jsonb_build_array(jsonb_build_object('batch_id', current_setting('test.writeoff_batch_a'), 'quantity', '2'))::text,
    '50000000-0000-0000-0000-000000003101'
  ),
  '22023',
  'The quantities selected from batches must add up to the write-off quantity',
  'selected batch quantities must equal the write-off total'
);

select lives_ok(
  format(
    'select public.record_inventory_write_off(
      %L, 5, %L, %L, %L::jsonb, %L
    )',
    '30000000-0000-0000-0000-000000003100',
    'spoiled',
    'Damaged during storage',
    jsonb_build_array(
      jsonb_build_object('batch_id', current_setting('test.writeoff_batch_a'), 'quantity', '2'),
      jsonb_build_object('batch_id', current_setting('test.writeoff_batch_b'), 'quantity', '3')
    )::text,
    '50000000-0000-0000-0000-000000003102'
  ),
  'a write-off can split quantities across two selected batches'
);

select lives_ok(
  format(
    'select public.record_inventory_write_off(
      %L, 5, %L, %L, %L::jsonb, %L
    )',
    '30000000-0000-0000-0000-000000003100',
    'spoiled',
    'Damaged during storage',
    jsonb_build_array(
      jsonb_build_object('batch_id', current_setting('test.writeoff_batch_a'), 'quantity', '2'),
      jsonb_build_object('batch_id', current_setting('test.writeoff_batch_b'), 'quantity', '3')
    )::text,
    '50000000-0000-0000-0000-000000003102'
  ),
  'retrying the same write-off request returns the original record'
);

select is(
  (select current_quantity from public.products where id = '30000000-0000-0000-0000-000000003100'),
  5.000::numeric,
  'the tracked product quantity is reduced exactly once'
);
select is(
  (select remaining_quantity from public.inventory_batches where id = current_setting('test.writeoff_batch_a')::uuid),
  3.000::numeric,
  'the first selected batch is reduced by its entered quantity'
);
select is(
  (select remaining_quantity from public.inventory_batches where id = current_setting('test.writeoff_batch_b')::uuid),
  2.000::numeric,
  'the second selected batch is reduced by its entered quantity'
);
select is(
  (select total_cost from public.inventory_write_offs where request_id = '50000000-0000-0000-0000-000000003102'),
  50.0000::numeric,
  'the write-off records the selected batches actual inventory cost'
);
select is(
  (select count(*) from public.inventory_write_off_allocations allocation
   join public.inventory_write_offs writeoff on writeoff.id = allocation.write_off_id
   where writeoff.request_id = '50000000-0000-0000-0000-000000003102'),
  2::bigint,
  'the write-off history retains both batch allocations'
);
select is(
  (select count(*) from public.inventory_movements
   where product_id = '30000000-0000-0000-0000-000000003100'
     and reason = 'Write-off · Spoiled'),
  1::bigint,
  'the write-off creates one inventory movement'
);

select lives_ok(
  $$ select public.record_inventory_write_off(
    '30000000-0000-0000-0000-000000003101', 2.5, 'expired', 'Past shelf life', '[]'::jsonb,
    '50000000-0000-0000-0000-000000003103'
  ) $$,
  'a non-batch product can be written off using weighted-average cost'
);
select is(
  (select total_cost from public.inventory_write_offs where request_id = '50000000-0000-0000-0000-000000003103'),
  12.5000::numeric,
  'a non-batch write-off snapshots weighted-average cost'
);
select is(
  (select current_quantity from public.products where id = '30000000-0000-0000-0000-000000003101'),
  7.500::numeric,
  'a non-batch product quantity is reduced exactly once'
);

select is(
  (select count(*) from public.inventory_write_offs where request_id = '50000000-0000-0000-0000-000000003102'),
  1::bigint,
  'the write-off request identifier prevents duplicate records'
);

reset role;
select * from finish();
rollback;
