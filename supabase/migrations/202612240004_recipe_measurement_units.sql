-- Allow recipe measurements to use a unit different from inventory.
-- Existing recipes remain measured in their inventory base unit.
create table public.recipe_ingredient_measurements (
  business_id uuid not null,
  recipe_ingredient_id uuid primary key,
  recipe_unit text not null check (length(btrim(recipe_unit)) between 1 and 24),
  base_units_per_recipe_unit numeric(18,6) not null check (base_units_per_recipe_unit > 0),
  conversion_accuracy text not null default 'exact' check (conversion_accuracy in ('exact','estimated')),
  updated_at timestamptz not null default now(),
  foreign key (business_id, recipe_ingredient_id)
    references public.recipe_ingredients(business_id, id) on delete cascade
);
alter table public.recipe_ingredient_measurements enable row level security;
revoke all on public.recipe_ingredient_measurements from public, anon, authenticated;
grant select on public.recipe_ingredient_measurements to authenticated;
create policy recipe_ingredient_measurements_read on public.recipe_ingredient_measurements
for select to authenticated using ((select private.is_active_business_member(business_id)));

insert into public.recipe_ingredient_measurements
  (business_id, recipe_ingredient_id, recipe_unit, base_units_per_recipe_unit, conversion_accuracy)
select ri.business_id, ri.id, p.base_unit, 1, 'exact'
from public.recipe_ingredients ri
join public.products p on p.id = ri.ingredient_product_id
on conflict (recipe_ingredient_id) do nothing;

create or replace function public.save_recipe_measurements(p_product_id uuid, p_measurements jsonb)
returns void language plpgsql security definer set search_path='' as $$
declare b uuid; role public.business_role; recipe uuid; expected integer;
begin
  if auth.uid() is null or auth.role() <> 'authenticated' then
    raise exception 'Authentication required' using errcode='42501';
  end if;
  if p_measurements is null or jsonb_typeof(p_measurements) <> 'array' then
    raise exception 'Invalid recipe measurements' using errcode='22023';
  end if;
  select business_id into b from public.products where id=p_product_id and is_active;
  role := private.active_business_role(b);
  if b is null or role not in ('owner','manager','employee') then
    raise exception 'Product unavailable' using errcode='42501';
  end if;
  if not exists(select 1 from public.business_modules where business_id=b and module::text='production' and enabled) then
    raise exception 'Production module disabled' using errcode='42501';
  end if;
  select id into recipe from public.recipes where business_id=b and product_id=p_product_id and is_active;
  if recipe is null then raise exception 'Recipe unavailable' using errcode='22023'; end if;
  select count(*) into expected from public.recipe_ingredients where business_id=b and recipe_id=recipe;
  if jsonb_array_length(p_measurements) <> expected then
    raise exception 'Measurements must be provided for every recipe ingredient' using errcode='22023';
  end if;
  if exists (
    select 1 from jsonb_array_elements(p_measurements) x
    where nullif(btrim(x->>'recipe_unit'),'') is null
       or length(btrim(x->>'recipe_unit')) > 24
       or coalesce((x->>'base_units_per_recipe_unit')::numeric,0) <= 0
       or coalesce(x->>'conversion_accuracy','') not in ('exact','estimated')
  ) then raise exception 'Each ingredient needs a valid unit and conversion' using errcode='22023'; end if;
  if exists (
    select 1 from jsonb_array_elements(p_measurements) x
    group by (x->>'recipe_ingredient_id')::uuid having count(*) > 1
  ) then raise exception 'Duplicate recipe measurements' using errcode='22023'; end if;
  if exists (
    select 1 from jsonb_array_elements(p_measurements) x
    where not exists(select 1 from public.recipe_ingredients ri
      where ri.id=(x->>'recipe_ingredient_id')::uuid and ri.business_id=b and ri.recipe_id=recipe)
  ) then raise exception 'Measurements do not match this recipe' using errcode='22023'; end if;
  insert into public.recipe_ingredient_measurements
    (business_id, recipe_ingredient_id, recipe_unit, base_units_per_recipe_unit, conversion_accuracy)
  select b, (x->>'recipe_ingredient_id')::uuid, btrim(x->>'recipe_unit'),
         (x->>'base_units_per_recipe_unit')::numeric,
         x->>'conversion_accuracy'
  from jsonb_array_elements(p_measurements) x
  on conflict (recipe_ingredient_id) do update set
    recipe_unit=excluded.recipe_unit,
    base_units_per_recipe_unit=excluded.base_units_per_recipe_unit,
    conversion_accuracy=excluded.conversion_accuracy,
    updated_at=now();
end $$;
revoke all on function public.save_recipe_measurements(uuid,jsonb) from public, anon, authenticated;
grant execute on function public.save_recipe_measurements(uuid,jsonb) to authenticated;

-- Keep recipe suggestions in recipe units, not inventory base units.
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
    where b.business_id=p_business_id and b.produced_at>now()-interval '365 days'
    group by b.recipe_id,u.ingredient_product_id
  )
  select i.recipe_id,i.id,i.ingredient_product_id,fp.name,ip.name,m.recipe_unit,
         i.quantity_per_serving,
         round(o.avg_base_use/m.base_units_per_recipe_unit,3),
         o.samples
  from public.recipe_ingredients i
  join obs o on o.recipe_id=i.recipe_id and o.ingredient_product_id=i.ingredient_product_id
  join public.recipe_ingredient_measurements m on m.recipe_ingredient_id=i.id and m.business_id=p_business_id
  join public.products ip on ip.id=i.ingredient_product_id
  join public.recipes r on r.id=i.recipe_id
  join public.products fp on fp.id=r.product_id
  where i.business_id=p_business_id and o.samples>=3
    and o.samples>i.dismissed_sample_count
    and abs((o.avg_base_use/m.base_units_per_recipe_unit)-i.quantity_per_serving)>=greatest(.001,i.quantity_per_serving*.05);
end $$;

create or replace function public.review_recipe_estimate_suggestion(p_recipe_ingredient_id uuid,p_accept boolean)
returns void language plpgsql security definer set search_path='' as $$
declare b uuid; rid uuid; n integer; avg_base numeric(18,6); factor numeric(18,6); avg_recipe numeric(18,3); role public.business_role;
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
    and pb.produced_at>now()-interval '365 days';
  select base_units_per_recipe_unit into factor
  from public.recipe_ingredient_measurements where recipe_ingredient_id=p_recipe_ingredient_id and business_id=b;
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

-- Production usage is always stored in inventory base units; keep the entered amount too.
alter table public.production_batch_ingredients
  add column if not exists measured_quantity numeric(18,3),
  add column if not exists measurement_unit text,
  add column if not exists measurement_accuracy text not null default 'exact'
    check (measurement_accuracy in ('exact','estimated'));

create or replace function public.record_production(p_recipe_id uuid,p_portions numeric,p_ingredients jsonb,p_notes text,p_request_id uuid)
returns uuid language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); b uuid; role public.business_role; output_id uuid; batch uuid; expected integer;
item record; output_product public.products%rowtype; payload jsonb; existing_payload jsonb; clean_notes text;
begin
  if actor is null or auth.role()<>'authenticated' then raise exception 'Authentication required' using errcode='42501'; end if;
  if p_request_id is null or p_portions is null or p_portions<=0 or p_portions<>round(p_portions,3)
     or p_ingredients is null or jsonb_typeof(p_ingredients)<>'array' then raise exception 'Invalid production details' using errcode='22023'; end if;
  clean_notes:=nullif(btrim(p_notes),'');
  payload:=jsonb_build_object('recipe_id',p_recipe_id,'portions',p_portions,'ingredients',p_ingredients,'notes',clean_notes);
  select business_id,product_id into b,output_id from public.recipes where id=p_recipe_id;
  role:=private.active_business_role(b);
  if b is null or role not in('owner','manager','employee') then raise exception 'Recipe unavailable' using errcode='42501'; end if;
  select id,request_payload into batch,existing_payload from public.production_batches where business_id=b and request_id=p_request_id;
  if found then if existing_payload is distinct from payload then raise exception 'This request key was already used for different production details' using errcode='23505'; end if; return batch; end if;
  if not exists(select 1 from public.recipes where id=p_recipe_id and is_active)
     or not exists(select 1 from public.business_modules where business_id=b and module::text='production' and enabled) then
    raise exception 'Recipe unavailable or module disabled' using errcode='42501';
  end if;
  select count(*) into expected from public.recipe_ingredients where business_id=b and recipe_id=p_recipe_id;
  if expected=0 or jsonb_array_length(p_ingredients)<>expected then raise exception 'Enter actual usage for every recipe ingredient' using errcode='22023'; end if;
  if exists(select 1 from jsonb_array_elements(p_ingredients) x group by (x->>'ingredient_product_id')::uuid having count(*)>1) then raise exception 'Duplicate production ingredients' using errcode='22023'; end if;
  if exists(select 1 from jsonb_array_elements(p_ingredients) x where coalesce((x->>'quantity_used')::numeric,0)<=0
       or (x->>'quantity_used')::numeric<>round((x->>'quantity_used')::numeric,3)
       or coalesce((x->>'measured_quantity')::numeric,(x->>'quantity_used')::numeric,0)<=0
       or coalesce(x->>'measurement_accuracy','exact') not in ('exact','estimated')) then
    raise exception 'Use positive quantities with up to 3 decimals' using errcode='22023';
  end if;
  if exists(select 1 from public.recipe_ingredients i where i.recipe_id=p_recipe_id and not exists(select 1 from jsonb_array_elements(p_ingredients) x where (x->>'ingredient_product_id')::uuid=i.ingredient_product_id))
     or exists(select 1 from jsonb_array_elements(p_ingredients) x where not exists(select 1 from public.recipe_ingredients i where i.recipe_id=p_recipe_id and i.ingredient_product_id=(x->>'ingredient_product_id')::uuid)) then
    raise exception 'Production ingredients do not match recipe' using errcode='22023';
  end if;
  perform p.id from public.products p where p.business_id=b and (p.id=output_id or p.id in(select (x->>'ingredient_product_id')::uuid from jsonb_array_elements(p_ingredients) x)) order by p.id for update;
  select * into output_product from public.products where id=output_id and business_id=b and is_active;
  if not found then raise exception 'Finished product inactive' using errcode='42501'; end if;
  insert into public.production_batches(business_id,request_id,request_payload,recipe_id,portions_produced,notes,created_by)
  values(b,p_request_id,payload,p_recipe_id,p_portions,clean_notes,actor)
  on conflict(business_id,request_id) do nothing returning id into batch;
  if batch is null then
    select id,request_payload into batch,existing_payload from public.production_batches where business_id=b and request_id=p_request_id;
    if existing_payload is distinct from payload then raise exception 'This request key was already used for different production details' using errcode='23505'; end if;
    return batch;
  end if;
  if exists(select 1 from public.products p join jsonb_array_elements(p_ingredients) x on p.id=(x->>'ingredient_product_id')::uuid
    where p.business_id=b and (not p.is_active or p.current_quantity<(x->>'quantity_used')::numeric)) then
    raise exception 'Insufficient ingredient stock' using errcode='23514';
  end if;
  insert into public.production_batch_ingredients(business_id,batch_id,ingredient_product_id,quantity_used,measured_quantity,measurement_unit,measurement_accuracy)
  select b,batch,(x->>'ingredient_product_id')::uuid,(x->>'quantity_used')::numeric(18,3),
         coalesce((x->>'measured_quantity')::numeric,(x->>'quantity_used')::numeric)::numeric(18,3),
         coalesce(x->>'measurement_unit',p.base_unit),coalesce(x->>'measurement_accuracy','exact')
  from jsonb_array_elements(p_ingredients) x
  join public.products p on p.id=(x->>'ingredient_product_id')::uuid and p.business_id=b;
  for item in select p.id,p.name,p.current_quantity,(x->>'quantity_used')::numeric(18,3) qty
    from public.products p join jsonb_array_elements(p_ingredients) x on p.id=(x->>'ingredient_product_id')::uuid
    where p.business_id=b order by p.id loop
    update public.products set current_quantity=item.current_quantity-item.qty where id=item.id;
    insert into public.inventory_movements(business_id,product_id,movement_type,quantity,quantity_before,quantity_after,reason,actor_user_id,source_type,source_reference)
    values(b,item.id,'stock_out',-item.qty,item.current_quantity,item.current_quantity-item.qty,'Ingredients used in production',actor,'production',batch);
  end loop;
  update public.products set current_quantity=current_quantity+p_portions where id=output_id;
  insert into public.inventory_movements(business_id,product_id,movement_type,quantity,quantity_before,quantity_after,reason,actor_user_id,source_type,source_reference)
  values(b,output_id,'stock_in',p_portions,output_product.current_quantity,output_product.current_quantity+p_portions,'Finished portions produced',actor,'production',batch);
  return batch;
end $$;
revoke all on function public.record_production(uuid,numeric,jsonb,text,uuid) from public,anon,authenticated;
grant execute on function public.record_production(uuid,numeric,jsonb,text,uuid) to authenticated;
