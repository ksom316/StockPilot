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
  select i.recipe_id,i.id,i.ingredient_product_id,fp.name,ip.name,ip.base_unit,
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
