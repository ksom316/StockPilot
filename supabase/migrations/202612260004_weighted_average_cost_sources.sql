-- Extend cost provenance for produced goods and blended inventory valuation.
-- Kept separate so PostgreSQL commits the enum values before later migrations use them.

alter type public.product_cost_source add value if not exists 'production';
alter type public.product_cost_source add value if not exists 'weighted_average';
