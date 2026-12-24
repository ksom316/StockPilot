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
