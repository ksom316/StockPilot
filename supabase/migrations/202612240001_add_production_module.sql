-- Add optional recipe and production capability.
alter type public.optional_module add value if not exists 'production';
alter type public.inventory_source_type add value if not exists 'production';
