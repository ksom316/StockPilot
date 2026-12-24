-- Existing workspaces need a row for the newly introduced optional module.
-- New workspaces receive it automatically from private.bootstrap_business(),
-- which enumerates the optional_module enum.
insert into public.business_modules (business_id, module, enabled)
select b.id, 'production'::public.optional_module, false
from public.businesses b
on conflict (business_id, module) do nothing;
