-- Keep net profit honest when a giveaway's inventory cost is unknown.
create or replace function public.get_financial_summary(
  p_business_id uuid,
  p_start_date date,
  p_end_date date
)
returns table (
  recorded_sales numeric(19, 4),
  sale_count bigint,
  sale_item_count bigint,
  costed_sale_item_count bigint,
  missing_cost_sale_item_count bigint,
  cost_coverage_complete boolean,
  estimated_product_cost numeric(19, 4),
  estimated_gross_profit numeric(19, 4),
  estimated_gross_margin numeric,
  operating_expenses numeric(19, 4),
  estimated_net_profit numeric(19, 4),
  estimated_net_margin numeric,
  purchase_receipts numeric(19, 4)
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_timezone text;
  v_start timestamptz;
  v_end timestamptz;
  v_purchasing_enabled boolean;
begin
  if p_start_date is null or p_end_date is null or p_start_date > p_end_date then
    raise exception 'A valid start and end date are required' using errcode = '22023';
  end if;
  if not private.has_finance_access(p_business_id) then
    raise exception 'Finance access is required' using errcode = '42501';
  end if;
  select business.timezone into v_timezone from public.businesses as business where business.id = p_business_id;
  v_start := p_start_date::timestamp at time zone v_timezone;
  v_end := (p_end_date + 1)::timestamp at time zone v_timezone;
  select exists (select 1 from public.business_modules where business_id = p_business_id and module = 'purchasing' and enabled)
    into v_purchasing_enabled;

  return query
  with selected_sales as (
    select sale.id, sale.total from public.sales as sale
    where sale.business_id = p_business_id and sale.sold_at >= v_start and sale.sold_at < v_end
  ), sale_stats as (
    select coalesce(sum(selected_sales.total), 0)::numeric(19,4) as revenue,
      count(*)::bigint as sales_count from selected_sales
  ), item_stats as (
    select count(item.id)::bigint as item_count,
      count(item.estimated_unit_cost_basis)::bigint as costed_count,
      coalesce(sum(round(item.inventory_quantity * item.estimated_unit_cost_basis, 4))
        filter (where item.estimated_unit_cost_basis is not null), 0)::numeric(19,4) as estimated_cost
    from selected_sales join public.sale_items as item on item.sale_id = selected_sales.id
  ), expense_stats as (
    select coalesce(sum(expense.amount), 0)::numeric(19,4) as total
    from public.expenses as expense where expense.business_id = p_business_id
      and not expense.voided and expense.expense_date between p_start_date and p_end_date
  ), giveaway_stats as (
    select not exists (
      select 1 from public.inventory_giveaways giveaway
      where giveaway.business_id = p_business_id
        and giveaway.created_at >= v_start and giveaway.created_at < v_end
        and not giveaway.cost_known
    ) as cost_coverage_complete
  ), purchase_stats as (
    select case when v_purchasing_enabled then coalesce(sum(purchase.total), 0)::numeric(19,4) else null end as total
    from public.purchases as purchase where purchase.business_id = p_business_id
      and purchase.received_at >= v_start and purchase.received_at < v_end
  )
  select sale_stats.revenue, sale_stats.sales_count, item_stats.item_count,
    item_stats.costed_count, item_stats.item_count - item_stats.costed_count,
    item_stats.item_count = item_stats.costed_count and giveaway_stats.cost_coverage_complete,
    case when item_stats.item_count = item_stats.costed_count then item_stats.estimated_cost else null end,
    case when item_stats.item_count = item_stats.costed_count then sale_stats.revenue - item_stats.estimated_cost else null end,
    case when item_stats.item_count = item_stats.costed_count and sale_stats.revenue > 0
      then round(((sale_stats.revenue - item_stats.estimated_cost) / sale_stats.revenue) * 100, 6) else null end,
    expense_stats.total,
    case when item_stats.item_count = item_stats.costed_count and giveaway_stats.cost_coverage_complete
      then sale_stats.revenue - item_stats.estimated_cost - expense_stats.total else null end,
    case when item_stats.item_count = item_stats.costed_count and giveaway_stats.cost_coverage_complete and sale_stats.revenue > 0
      then round(((sale_stats.revenue - item_stats.estimated_cost - expense_stats.total) / sale_stats.revenue) * 100, 6) else null end,
    purchase_stats.total
  from sale_stats cross join item_stats cross join expense_stats cross join giveaway_stats cross join purchase_stats;
end;
$$;

revoke all on function public.get_financial_summary(uuid,date,date) from public,anon,authenticated;
grant execute on function public.get_financial_summary(uuid,date,date) to authenticated;

comment on function public.get_financial_summary(uuid,date,date) is
  'Owner/manager Finance summary. Net profit is withheld when sales cost or giveaway cost coverage is incomplete.';
