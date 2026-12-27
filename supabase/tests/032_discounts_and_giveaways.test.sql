begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

insert into auth.users (id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
values
 ('00000000-0000-0000-0000-000000003200','authenticated','authenticated','promotion-owner@basis.test','',now(),'{"provider":"email","providers":["email"]}','{"display_name":"Promotion Owner"}',now(),now()),
 ('00000000-0000-0000-0000-000000003201','authenticated','authenticated','promotion-employee@basis.test','',now(),'{"provider":"email","providers":["email"]}','{"display_name":"Promotion Employee"}',now(),now());

insert into public.businesses(id,name,currency,owner_user_id)
values('10000000-0000-0000-0000-000000003200','Promotion Test','GHS','00000000-0000-0000-0000-000000003200');

insert into public.business_members(business_id,user_id,role,status)
values('10000000-0000-0000-0000-000000003200','00000000-0000-0000-0000-000000003201','employee','active');

insert into public.business_modules(business_id,module,enabled)
values
 ('10000000-0000-0000-0000-000000003200','sales',true),
 ('10000000-0000-0000-0000-000000003200','expenses',true)
on conflict (business_id,module) do update set enabled = excluded.enabled;

insert into public.products(id,business_id,name,sku,base_unit,purchase_unit,purchase_conversion_quantity,cost_price,cost_source,selling_price,batch_tracked)
values
 ('30000000-0000-0000-0000-000000003200','10000000-0000-0000-0000-000000003200','Discount Product','DISC-01','piece','piece',1,10,'manual',20,false),
 ('30000000-0000-0000-0000-000000003201','10000000-0000-0000-0000-000000003200','Giveaway Product','GIVE-01','piece','piece',1,10,'manual',25,true);

set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select public.record_inventory_movement('30000000-0000-0000-0000-000000003200','stock_in',10,'Sale stock','manual',null);
select public.record_inventory_movement('30000000-0000-0000-0000-000000003201','stock_in',5,'First giveaway lot','manual','40000000-0000-0000-0000-000000003200');
select public.record_inventory_movement('30000000-0000-0000-0000-000000003201','stock_in',5,'Second giveaway lot','manual','40000000-0000-0000-0000-000000003201');
reset role;

select set_config('test.giveaway_batch_a',(
 select id::text from public.inventory_batches where product_id='30000000-0000-0000-0000-000000003201' and source_reference='40000000-0000-0000-0000-000000003200'
),true);
select set_config('test.giveaway_batch_b',(
 select id::text from public.inventory_batches where product_id='30000000-0000-0000-0000-000000003201' and source_reference='40000000-0000-0000-0000-000000003201'
),true);

set local role authenticated;
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-000000003200","role":"authenticated"}',true);
select lives_ok(
 $$ select public.save_product_discount('30000000-0000-0000-0000-000000003200','Launch offer','percentage',10,now()-interval '1 minute',null,true) $$,
 'an owner can create a product discount'
);
reset role;

set local role authenticated;
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-000000003201","role":"authenticated"}',true);
select throws_ok(
 $$ select public.save_product_discount('30000000-0000-0000-0000-000000003200','Unauthorized','percentage',20,now(),null,true) $$,
 '42501','Only owners and managers can manage discounts',
 'an employee cannot create or change discounts'
);
select throws_ok(
 $$ select public.record_sale_with_batches('[{"product_id":"30000000-0000-0000-0000-000000003200","quantity":"1","unit_price":"20","selling_unit":"piece","batch_allocations":[]}]'::jsonb,null) $$,
 '42501','This product has an active discount. Use the displayed discounted price.',
 'a salesperson cannot bypass an active product discount'
);
select lives_ok(
 $$ select public.record_sale_with_batches('[{"product_id":"30000000-0000-0000-0000-000000003200","quantity":"1","unit_price":"18","selling_unit":"piece","batch_allocations":[]}]'::jsonb,null) $$,
 'a salesperson can sell at the active discounted price'
);
select is(
 (select discount_amount_snapshot from public.sale_items where product_id='30000000-0000-0000-0000-000000003200' order by created_at desc limit 1),
 2.0000::numeric,
 'the sale snapshots the per-unit discount'
);
select is(
 (select discount_title_snapshot from public.sale_items where product_id='30000000-0000-0000-0000-000000003200' order by created_at desc limit 1),
 'Launch offer'::text,
 'the sale preserves the discount name used at checkout'
);
select is(
 (select total from public.sales order by sold_at desc limit 1),
 18.0000::numeric,
 'sale revenue uses the discounted selling price'
);
select throws_ok(
 format(
  'select public.record_inventory_giveaway(%L,1,null,null,''[]''::jsonb,%L)',
  '30000000-0000-0000-0000-000000003201','50000000-0000-0000-0000-000000003200'
 ),
 '42501','Only owners and managers can record giveaways',
 'an employee cannot record a giveaway'
);
reset role;

set local role authenticated;
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-000000003200","role":"authenticated"}',true);
select lives_ok(
 format(
  'select public.record_inventory_giveaway(%L,5,%L,%L,%L::jsonb,%L)',
  '30000000-0000-0000-0000-000000003201','Community event','Product sampling',
  jsonb_build_array(
   jsonb_build_object('batch_id',current_setting('test.giveaway_batch_a'),'quantity','2'),
   jsonb_build_object('batch_id',current_setting('test.giveaway_batch_b'),'quantity','3')
  )::text,
  '50000000-0000-0000-0000-000000003201'
 ),
 'an owner can give away stock split across multiple batches'
);
select is(
 (select current_quantity from public.products where id='30000000-0000-0000-0000-000000003201'),
 5.000::numeric,
 'giveaway quantity is deducted from product stock once'
);
select is(
 (select total_cost from public.inventory_giveaways where request_id='50000000-0000-0000-0000-000000003201'),
 50.0000::numeric,
 'giveaway cost uses the selected batches actual cost'
);
select is(
 (select amount from public.expenses where description='Giveaway · Giveaway Product' and not voided),
 50.0000::numeric,
 'known giveaway cost is recorded as a promotional expense'
);
select throws_ok(
 format('select public.void_expense(%L,%L)',
   (select expense_id from public.inventory_giveaways where request_id='50000000-0000-0000-0000-000000003201')::text,
   'Incorrectly void giveaway expense'),
 '23514','Giveaway expenses cannot be edited or voided independently',
 'a giveaway expense cannot be voided without reversing the giveaway'
);
select is(
 (select remaining_quantity from public.inventory_batches where id=current_setting('test.giveaway_batch_a')::uuid),
 3.000::numeric,
 'the first selected batch is reduced by its entered quantity'
);
select is(
 (select remaining_quantity from public.inventory_batches where id=current_setting('test.giveaway_batch_b')::uuid),
 2.000::numeric,
 'the second selected batch is reduced by its entered quantity'
);
select is(
 (select estimated_net_profit from public.get_financial_summary('10000000-0000-0000-0000-000000003200',current_date,current_date)),
 -42.0000::numeric,
 'net profit includes the giveaway cost as an expense'
);
reset role;
select * from finish();
rollback;
