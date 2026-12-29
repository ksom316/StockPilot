begin;
create extension if not exists pgtap with schema extensions;
select plan(18);

insert into auth.users(id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
values
('00000000-0000-0000-0000-000000000901','authenticated','authenticated','production-owner@basis.test','',now(),'{"provider":"email","providers":["email"]}','{"display_name":"Production Owner"}',now(),now()),
('00000000-0000-0000-0000-000000000902','authenticated','authenticated','production-other@basis.test','',now(),'{"provider":"email","providers":["email"]}','{"display_name":"Other Owner"}',now(),now());

insert into public.businesses(id,name,currency,owner_user_id)
values
('10000000-0000-0000-0000-000000000901','Production Test Business','GHS','00000000-0000-0000-0000-000000000901'),
('10000000-0000-0000-0000-000000000902','Other Production Business','GHS','00000000-0000-0000-0000-000000000902');

update public.business_modules set enabled=true
where business_id='10000000-0000-0000-0000-000000000901' and module='production';

insert into public.products(id,business_id,name,sku,base_unit,purchase_unit,purchase_conversion_quantity)
values
('30000000-0000-0000-0000-000000000901','10000000-0000-0000-0000-000000000901','Jollof Rice','JOLLOF','portion','portion',1),
('30000000-0000-0000-0000-000000000902','10000000-0000-0000-0000-000000000901','Rice','RICE','g','kg',1000),
('30000000-0000-0000-0000-000000000903','10000000-0000-0000-0000-000000000901','Tomato Paste','TOMATO','g','kg',1000),
('30000000-0000-0000-0000-000000000904','10000000-0000-0000-0000-000000000902','Other Tenant Product','OTHER','g','g',1);

set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select public.record_inventory_movement('30000000-0000-0000-0000-000000000902','stock_in',2000,'Production test stock','system','40000000-0000-0000-0000-000000000901');
select public.record_inventory_movement('30000000-0000-0000-0000-000000000903','stock_in',1000,'Production test stock','system','40000000-0000-0000-0000-000000000902');
reset role;

set local role authenticated;
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-000000000901","role":"authenticated"}',true);
select set_config('test.recipe_id',public.save_recipe(
'30000000-0000-0000-0000-000000000901','estimate',
'[{"ingredient_product_id":"30000000-0000-0000-0000-000000000902","quantity_per_serving":2},{"ingredient_product_id":"30000000-0000-0000-0000-000000000903","quantity_per_serving":1}]'::jsonb
)::text,true);
select lives_ok($test$select public.record_production(current_setting('test.recipe_id')::uuid,10,'[{"ingredient_product_id":"30000000-0000-0000-0000-000000000902","quantity_used":20},{"ingredient_product_id":"30000000-0000-0000-0000-000000000903","quantity_used":10}]'::jsonb,'first batch','50000000-0000-0000-0000-000000000901')$test$,'authorized member can record production');
select lives_ok($test$select public.record_production(current_setting('test.recipe_id')::uuid,10,'[{"ingredient_product_id":"30000000-0000-0000-0000-000000000902","quantity_used":22},{"ingredient_product_id":"30000000-0000-0000-0000-000000000903","quantity_used":11}]'::jsonb,'second batch','50000000-0000-0000-0000-000000000902')$test$,'second production sample is recorded');
select lives_ok($test$select public.record_production(current_setting('test.recipe_id')::uuid,10,'[{"ingredient_product_id":"30000000-0000-0000-0000-000000000902","quantity_used":24},{"ingredient_product_id":"30000000-0000-0000-0000-000000000903","quantity_used":12}]'::jsonb,'third batch','50000000-0000-0000-0000-000000000903')$test$,'third production sample is recorded');
reset role;

select is((select current_quantity from public.products where id='30000000-0000-0000-0000-000000000902'),1934.000::numeric,'actual ingredient quantities are deducted from inventory');
select is((select current_quantity from public.products where id='30000000-0000-0000-0000-000000000903'),967.000::numeric,'second ingredient is deducted too');
select is((select current_quantity from public.products where id='30000000-0000-0000-0000-000000000901'),30.000::numeric,'finished portions are added to inventory');
select is((select count(*) from public.production_batches where business_id='10000000-0000-0000-0000-000000000901'),3::bigint,'each cooking session is retained as a batch');
select is((select count(*) from public.inventory_movements where source_type='production' and business_id='10000000-0000-0000-0000-000000000901'),9::bigint,'each batch records ingredient and finished-product movements');
select is(public.record_production(current_setting('test.recipe_id')::uuid,10,'[{"ingredient_product_id":"30000000-0000-0000-0000-000000000902","quantity_used":20},{"ingredient_product_id":"30000000-0000-0000-0000-000000000903","quantity_used":10}]'::jsonb,'first batch','50000000-0000-0000-0000-000000000901'),(select id from public.production_batches where request_id='50000000-0000-0000-0000-000000000901'),'retry with the same request key returns the original batch');
select is((select current_quantity from public.products where id='30000000-0000-0000-0000-000000000902'),1934.000::numeric,'retry does not deduct ingredient stock twice');
select throws_ok($test$select public.record_production(current_setting('test.recipe_id')::uuid,11,'[{"ingredient_product_id":"30000000-0000-0000-0000-000000000902","quantity_used":20},{"ingredient_product_id":"30000000-0000-0000-0000-000000000903","quantity_used":10}]'::jsonb,'different payload','50000000-0000-0000-0000-000000000901')$test$,'23505',null,'a request key cannot be reused for different production details');

set local role authenticated;
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-000000000902","role":"authenticated"}',true);
select throws_ok($test$select public.record_production(current_setting('test.recipe_id')::uuid,1,'[]'::jsonb,'tenant test','50000000-0000-0000-0000-000000000904')$test$,'42501',null,'another business owner cannot record production for this recipe');
reset role;

set local role authenticated;
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-000000000901","role":"authenticated"}',true);
select is((select suggested_quantity from public.get_recipe_estimate_suggestions('10000000-0000-0000-0000-000000000901') where ingredient_product_id='30000000-0000-0000-0000-000000000902'),2.200::numeric,'three production batches produce a per-serving estimate');
select lives_ok($$select public.review_recipe_estimate_suggestion((select id from public.recipe_ingredients where ingredient_product_id='30000000-0000-0000-0000-000000000902'),true)$$,'owner can accept a suggested estimate');
reset role;
select is((select quantity_per_serving from public.recipe_ingredients where ingredient_product_id='30000000-0000-0000-0000-000000000902'),2.200::numeric,'accepted suggestion updates the recipe quantity');
select is((select (recipe_snapshot #>> '{ingredients,0,quantityPerServing}')::numeric from public.production_batches where request_id='50000000-0000-0000-0000-000000000901'),2.000::numeric,'production history keeps the original standard after the recipe is updated');
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-000000000901","role":"authenticated"}',true);
select lives_ok($test$select public.record_production_with_waste(
  current_setting('test.recipe_id')::uuid,12,11,1,
  '[{"ingredient_product_id":"30000000-0000-0000-0000-000000000902","quantity_used":22},{"ingredient_product_id":"30000000-0000-0000-0000-000000000903","quantity_used":11}]'::jsonb,
  'planned output test','50000000-0000-0000-0000-000000000905'
)$test$,'production run accepts a planned output separately from actual output');
reset role;
select is((select expected_portions from public.production_batches where request_id='50000000-0000-0000-0000-000000000905'),12.000::numeric,'planned output is retained in production history');

select * from finish();
rollback;
