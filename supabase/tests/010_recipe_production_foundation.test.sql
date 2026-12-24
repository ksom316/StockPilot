begin;

create extension if not exists pgtap with schema extensions;
select plan(14);

select has_table('public', 'recipes', 'recipe definitions table exists');
select has_table('public', 'recipe_ingredients', 'recipe ingredient table exists');
select has_table('public', 'production_batches', 'production batches table exists');
select has_table('public', 'production_batch_ingredients', 'production ingredient snapshots table exists');

select has_column('public', 'recipes', 'quantity_mode', 'recipes store exact or estimated quantity mode');
select has_column('public', 'recipe_ingredients', 'quantity_per_serving', 'recipes store ingredient quantity per serving');
select has_column('public', 'production_batches', 'portions_produced', 'production records store portions produced');
select has_column('public', 'production_batch_ingredients', 'quantity_used', 'production records preserve actual ingredient quantities');

select ok(has_table_privilege('authenticated', 'public.recipes', 'SELECT'), 'authenticated members can read recipes through RLS');
select ok(not has_table_privilege('authenticated', 'public.recipes', 'INSERT'), 'clients cannot directly insert recipes');
select ok(not has_table_privilege('authenticated', 'public.recipe_ingredients', 'UPDATE'), 'clients cannot directly alter recipe ingredients');
select ok(not has_table_privilege('authenticated', 'public.production_batches', 'INSERT'), 'clients cannot directly insert production batches');

select ok(has_function_privilege('authenticated', 'public.save_recipe(uuid,text,jsonb)', 'EXECUTE'), 'authenticated users can call the authorized recipe save function');
select ok(has_function_privilege('authenticated', 'public.record_production(uuid,numeric,jsonb,text,uuid)', 'EXECUTE'), 'authenticated users can call the authorized production function');
select ok(not has_function_privilege('anon', 'public.record_production(uuid,numeric,jsonb,text,uuid)', 'EXECUTE'), 'anonymous users cannot record production');

select * from finish();
rollback;
