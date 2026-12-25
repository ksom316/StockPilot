-- Archive a recipe's instructions without deleting the finished product or production history.
-- Keep the recipe row as the historical link used by production_batches.
create or replace function public.delete_recipe(p_recipe_id uuid)
returns void
language plpgsql
security definer
set search_path=''
as $$
declare
  b uuid;
  r public.business_role;
begin
  if auth.uid() is null or auth.role() <> 'authenticated' then
    raise exception 'Authentication required' using errcode='42501';
  end if;

  select business_id into b
  from public.recipes
  where id = p_recipe_id
  for update;

  r := private.active_business_role(b);
  if b is null or r not in ('owner','manager') then
    raise exception 'Only an owner or manager can delete recipes' using errcode='42501';
  end if;

  if not exists (
    select 1 from public.business_modules
    where business_id=b and module::text='production' and enabled
  ) then
    raise exception 'Production module disabled' using errcode='42501';
  end if;

  -- Ingredient rows and their measurement settings are recipe instructions.
  -- Batch ingredient snapshots and stock movements are separate and remain intact.
  delete from public.recipe_ingredients
  where business_id=b and recipe_id=p_recipe_id;

  update public.recipes
  set is_active=false, updated_at=now()
  where business_id=b and id=p_recipe_id;
end;
$$;

revoke all on function public.delete_recipe(uuid) from public,anon,authenticated;
grant execute on function public.delete_recipe(uuid) to authenticated;
