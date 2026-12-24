-- Keep suggestion calculations in the recipe's selected unit.
create or replace function public.get_recipe_estimate_suggestions(p_business_id uuid)
returns table(recipe_id uuid,recipe_ingredient_id uuid,ingredient_product_id uuid,product_name text,ingredient_name text,base_unit text,current_quantity numeric,suggested_quantity numeric,samples integer)
language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null or private.active_business_role(p_business_id) not in('owner','manager','employee')
   or not exists(select 1 from public.business_modules where business_id=p_business_id and module::text='production' and enabled) then
   raise exception 'Production access required' using errcode='42501';
 end if;
 return query
 with obs as (
   select b.recipe_id,u.ingredient_product_id,count(*)::integer samples,
          sum(u.quantity_used)/sum(b.portions_produced) avg_base_use
   from public.production_batches b
   join public.production_batch_ingredients u on u.batch_id=b.id and u.business_id=p_business_id
   where b.business_id=p_business_id and b.produced_at>now()-interval '365 days' and u.measurement_accuracy='exact'
   group by b.recipe_id,u.ingredient_product_id
 )
 select i.recipe_id,i.id,i.ingredient_product_id,fp.name,ip.name,coalesce(m.recipe_unit,ip.base_unit),
        i.quantity_per_serving,
        round((o.avg_base_use / coalesce(m.base_units_per_recipe_unit,1))::numeric,3),
        o.samples
 from public.recipe_ingredients i
 join obs o on o.recipe_id=i.recipe_id and o.ingredient_product_id=i.ingredient_product_id
 join public.products ip on ip.id=i.ingredient_product_id
 join public.recipes r on r.id=i.recipe_id
 join public.products fp on fp.id=r.product_id
 left join public.recipe_ingredient_measurements m on m.recipe_ingredient_id=i.id
 where i.business_id=p_business_id and o.samples>=3 and o.samples>i.dismissed_sample_count
   and abs((o.avg_base_use/coalesce(m.base_units_per_recipe_unit,1))-i.quantity_per_serving)>=greatest(.001,i.quantity_per_serving*.05);
end $$;

create or replace function public.review_recipe_estimate_suggestion(p_recipe_ingredient_id uuid,p_accept boolean)
returns void language plpgsql security definer set search_path='' as $$
declare b uuid; rid uuid; n integer; avg_base numeric(18,6); avg_recipe numeric(18,3);
        factor numeric(18,6); role public.business_role;
begin
 select business_id,recipe_id into b,rid from public.recipe_ingredients where id=p_recipe_ingredient_id;
 role:=private.active_business_role(b);
 if b is null or role not in('owner','manager','employee')
   or not exists(select 1 from public.business_modules where business_id=b and module::text='production' and enabled) then
   raise exception 'Recipe unavailable' using errcode='42501';
 end if;
 select count(*),sum(u.quantity_used)/sum(pb.portions_produced)
 into n,avg_base
 from public.production_batches pb
 join public.production_batch_ingredients u on u.batch_id=pb.id and u.business_id=b
 join public.recipe_ingredients i on i.recipe_id=rid and i.ingredient_product_id=u.ingredient_product_id
 where pb.business_id=b and pb.recipe_id=rid and i.id=p_recipe_ingredient_id
   and pb.produced_at>now()-interval '365 days' and u.measurement_accuracy='exact';
 select coalesce(m.base_units_per_recipe_unit,1) into factor
 from public.recipe_ingredients i left join public.recipe_ingredient_measurements m on m.recipe_ingredient_id=i.id
 where i.id=p_recipe_ingredient_id;
 avg_recipe:=round(avg_base/factor,3);
 if n<3 or avg_recipe is null or avg_recipe<=0 then raise exception 'Not enough production history' using errcode='22023'; end if;
 if p_accept is null then raise exception 'Choose whether to accept or dismiss the suggestion' using errcode='22023'; end if;
 if role not in('owner','manager') then raise exception 'Only an owner or manager can review recipe estimates' using errcode='42501'; end if;
 if p_accept then
   update public.recipe_ingredients set quantity_per_serving=avg_recipe,dismissed_sample_count=n where id=p_recipe_ingredient_id;
   update public.recipes set quantity_mode='learned' where id=rid;
 else
   update public.recipe_ingredients set dismissed_sample_count=n where id=p_recipe_ingredient_id;
 end if;
end $$;
