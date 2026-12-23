-- Basis: unlimited historical custom ranges.
-- Analytics trends remain daily up to 366 days and become monthly beyond that.
-- StockPilot Phase 8A: bounded, descriptive operational dashboard aggregates.
-- Finance remains the responsibility of get_financial_summary.

create or replace function public.get_business_overview(
  p_business_id uuid,
  p_start_date date,
  p_end_date date
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_role public.business_role;
  v_timezone text;
  v_start timestamptz;
  v_end timestamptz;
  v_sales_enabled boolean;
  v_purchasing_enabled boolean;
  v_purchasing_available boolean;
  v_result jsonb;
begin
  if (select auth.uid()) is null or (select auth.role()) <> 'authenticated' then
    raise exception 'An authenticated user is required' using errcode = '42501';
  end if;
  if p_business_id is null or p_start_date is null or p_end_date is null
    or p_start_date > p_end_date then
    raise exception 'A valid date range is required' using errcode = '22023';
  end if;

  v_role := private.active_business_role(p_business_id);
  if v_role is null then
    raise exception 'Business is unavailable' using errcode = '42501';
  end if;

  select business.timezone into v_timezone
  from public.businesses as business where business.id = p_business_id;
  v_start := p_start_date::timestamp at time zone v_timezone;
  v_end := (p_end_date + 1)::timestamp at time zone v_timezone;

  select coalesce(bool_or(module.enabled) filter (where module.module = 'sales'), false),
         coalesce(bool_or(module.enabled) filter (where module.module = 'purchasing'), false)
  into v_sales_enabled, v_purchasing_enabled
  from public.business_modules as module
  where module.business_id = p_business_id;

  v_purchasing_available := v_purchasing_enabled and v_role in ('owner', 'manager', 'employee');

  with inventory as (
    select count(*) filter (where product.is_active)::bigint as active_products,
      count(*) filter (where product.is_active and product.current_quantity = 0)::bigint as out_of_stock_products,
      count(*) filter (where product.is_active and product.current_quantity > 0
        and product.current_quantity <= product.low_stock_threshold)::bigint as low_stock_products
    from public.products as product
    where product.business_id = p_business_id
  )
  select jsonb_build_object(
    'business_id', p_business_id,
    'start_date', p_start_date,
    'end_date', p_end_date,
    'timezone', v_timezone,
    'inventory', jsonb_build_object(
      'active_products', inventory.active_products,
      'low_stock_products', inventory.low_stock_products,
      'out_of_stock_products', inventory.out_of_stock_products
    ),
    'sales', case when v_sales_enabled then (
      with selected_sales as (
        select sale.id, sale.sold_at, sale.total
        from public.sales as sale
        where sale.business_id = p_business_id and sale.sold_at >= v_start and sale.sold_at < v_end
      ), summary as (
        select coalesce(sum(total), 0)::numeric(19,4) as recorded_sales,
          count(*)::bigint as sale_count,
          case when count(*) = 0 then null::numeric(19,4)
            else round(sum(total) / count(*)::numeric, 4)::numeric(19,4) end as average_recorded_sale,
          coalesce((select sum(item.quantity) from selected_sales as s
            join public.sale_items as item on item.business_id = p_business_id and item.sale_id = s.id), 0)::numeric as units_sold
        from selected_sales
      ), product_totals as (
        select item.product_id,
          (array_agg(item.product_name order by s.sold_at desc, s.id desc))[1] as product_name,
          (array_agg(item.product_sku order by s.sold_at desc, s.id desc))[1] as product_sku,
          sum(item.quantity)::numeric as units_sold,
          sum(item.line_total)::numeric(19,4) as recorded_sales
        from selected_sales as s
        join public.sale_items as item on item.business_id = p_business_id and item.sale_id = s.id
        group by item.product_id
      ), trend_totals as (
        select case when p_end_date - p_start_date + 1 > 366 then date_trunc('month', s.sold_at at time zone v_timezone)::date else (s.sold_at at time zone v_timezone)::date end as local_date,
          sum(s.total)::numeric(19,4) as recorded_sales, count(*)::bigint as sale_count
        from selected_sales as s group by 1
      )
      select jsonb_build_object(
        'enabled', true,
        'recorded_sales', summary.recorded_sales::text,
        'sale_count', summary.sale_count,
        'average_recorded_sale', summary.average_recorded_sale::text,
        'units_sold', summary.units_sold::text,
        'top_products_by_units_sold', coalesce((
          select jsonb_agg(jsonb_build_object(
            'product_id', top.product_id,
            'product_name', top.product_name,
            'product_sku', top.product_sku,
            'units_sold', top.units_sold::text,
            'recorded_sales', top.recorded_sales::text
          ) order by top.units_sold desc, top.product_name, top.product_id)
          from (select * from product_totals order by units_sold desc, product_name, product_id limit 5) as top
        ), '[]'::jsonb),
        'daily_trend', coalesce((
          select jsonb_agg(jsonb_build_object(
            'date', days.local_date::date,
            'recorded_sales', coalesce(trend.recorded_sales, 0)::numeric(19,4)::text,
            'sale_count', coalesce(trend.sale_count, 0)::bigint
          ) order by days.local_date)
          from generate_series(case when p_end_date - p_start_date + 1 > 366 then date_trunc('month', p_start_date::timestamp) else p_start_date::timestamp end, case when p_end_date - p_start_date + 1 > 366 then date_trunc('month', p_end_date::timestamp) else p_end_date::timestamp end, case when p_end_date - p_start_date + 1 > 366 then interval '1 month' else interval '1 day' end) as days(local_date)
          left join trend_totals as trend on trend.local_date = days.local_date::date
        ), '[]'::jsonb)
      ) from summary
    ) else jsonb_build_object('enabled', false) end,
    'purchasing', case when v_purchasing_available then (
      with selected_purchases as (
        select purchase.id, purchase.total from public.purchases as purchase
        where purchase.business_id = p_business_id and purchase.received_at >= v_start and purchase.received_at < v_end
      ), summary as (
        select coalesce(sum(total), 0)::numeric(19,4) as purchase_receipts,
          count(*)::bigint as receipt_count,
          coalesce((select sum(item.quantity) from selected_purchases as p
            join public.purchase_items as item on item.business_id = p_business_id and item.purchase_id = p.id), 0)::numeric as quantity_received
        from selected_purchases
      )
      select jsonb_build_object(
        'enabled', true,
        'available', true,
        'receipt_count', summary.receipt_count,
        'purchase_receipts', summary.purchase_receipts::text,
        'quantity_received', summary.quantity_received::text
      ) from summary
    ) else jsonb_build_object(
      'enabled', v_purchasing_enabled,
      'available', false
    ) end
  ) into v_result
  from inventory;

  return v_result;
end;
$$;

revoke all on function public.get_business_overview(uuid, date, date) from public, anon, authenticated;
grant execute on function public.get_business_overview(uuid, date, date) to authenticated;

comment on function public.get_business_overview(uuid,date,date) is
  'Business-scoped descriptive overview for Inventory, Sales, and authorized Purchasing. Dates are inclusive business-local days; exact numeric values are returned as decimal strings. Finance remains in get_financial_summary.';

-- Phase 14A: bounded, business-local analytics trends. Existing overview and
-- finance RPCs remain the canonical summary calculations.
create or replace function public.get_analytics_workspace(
  p_business_id uuid,
  p_start_date date,
  p_end_date date
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_role public.business_role;
  v_timezone text;
  v_start timestamptz;
  v_end timestamptz;
  v_analytics_enabled boolean;
  v_sales_enabled boolean;
  v_purchasing_enabled boolean;
  v_purchasing_available boolean;
  v_finance_enabled boolean;
  v_result jsonb;
begin
  if (select auth.uid()) is null or (select auth.role()) <> 'authenticated' then
    raise exception 'An authenticated user is required' using errcode = '42501';
  end if;
  if p_business_id is null or p_start_date is null or p_end_date is null
    or p_start_date > p_end_date then
    raise exception 'A valid date range is required' using errcode = '22023';
  end if;

  v_role := private.active_business_role(p_business_id);
  if v_role is null then
    raise exception 'Business is unavailable' using errcode = '42501';
  end if;
  select business.timezone into v_timezone from public.businesses as business where business.id = p_business_id;
  select
    coalesce(bool_or(module.enabled) filter (where module.module = 'analytics'), false),
    coalesce(bool_or(module.enabled) filter (where module.module = 'sales'), false),
    coalesce(bool_or(module.enabled) filter (where module.module = 'purchasing'), false)
  into v_analytics_enabled, v_sales_enabled, v_purchasing_enabled
  from public.business_modules as module where module.business_id = p_business_id;
  if not v_analytics_enabled then
    raise exception 'Analytics is not enabled for this business' using errcode = '42501';
  end if;
  v_purchasing_available := v_purchasing_enabled and v_role in ('owner', 'manager', 'employee');
  v_finance_enabled := private.has_finance_access(p_business_id);
  v_start := p_start_date::timestamp at time zone v_timezone;
  v_end := (p_end_date + 1)::timestamp at time zone v_timezone;

  with days as (
    select generate_series(case when p_end_date - p_start_date + 1 > 366 then date_trunc('month', p_start_date::timestamp) else p_start_date::timestamp end, case when p_end_date - p_start_date + 1 > 366 then date_trunc('month', p_end_date::timestamp) else p_end_date::timestamp end, case when p_end_date - p_start_date + 1 > 366 then interval '1 month' else interval '1 day' end)::date as local_date
  ), selected_sales as (
    select sale.id, sale.sold_at, sale.total from public.sales as sale
    where v_sales_enabled and sale.business_id = p_business_id and sale.sold_at >= v_start and sale.sold_at < v_end
  ), sales_by_day as (
    select case when p_end_date - p_start_date + 1 > 366 then date_trunc('month', sale.sold_at at time zone v_timezone)::date else (sale.sold_at at time zone v_timezone)::date end as local_date, sum(sale.total)::numeric(19,4) as recorded_sales, count(*)::bigint as sale_count
    from selected_sales as sale group by 1
  ), product_totals as (
    select item.product_id,
      (array_agg(item.product_name order by sale.sold_at desc, sale.id desc))[1] as product_name,
      (array_agg(item.product_sku order by sale.sold_at desc, sale.id desc))[1] as product_sku,
      sum(item.quantity)::numeric as units_sold, sum(item.line_total)::numeric(19,4) as recorded_sales
    from selected_sales as sale join public.sale_items as item on item.business_id = p_business_id and item.sale_id = sale.id
    group by item.product_id
  ), selected_purchases as (
    select purchase.id, purchase.received_at, purchase.total from public.purchases as purchase
    where v_purchasing_available and purchase.business_id = p_business_id and purchase.received_at >= v_start and purchase.received_at < v_end
  ), purchases_by_day as (
    select case when p_end_date - p_start_date + 1 > 366 then date_trunc('month', purchase.received_at at time zone v_timezone)::date else (purchase.received_at at time zone v_timezone)::date end as local_date, sum(purchase.total)::numeric(19,4) as purchase_receipts, count(*)::bigint as receipt_count
    from selected_purchases as purchase group by 1
  ), selected_expenses as (
    select case when p_end_date - p_start_date + 1 > 366 then date_trunc('month', expense.expense_date::timestamp)::date else expense.expense_date end as expense_date, sum(expense.amount)::numeric(19,4) as operating_expenses
    from public.expenses as expense
    where v_finance_enabled and expense.business_id = p_business_id and not expense.voided and expense.expense_date between p_start_date and p_end_date
    group by 1
  ), financial_by_day as (
    select case when p_end_date - p_start_date + 1 > 366 then date_trunc('month', sale.sold_at at time zone v_timezone)::date else (sale.sold_at at time zone v_timezone)::date end as local_date,
      count(item.id)::bigint as sale_item_count,
      count(item.id) filter (where item.estimated_unit_cost_basis is null)::bigint as missing_cost_count,
      coalesce(sum(item.line_total - (item.quantity * item.estimated_unit_cost_basis)) filter (where item.estimated_unit_cost_basis is not null), 0)::numeric(19,4) as gross_profit
    from selected_sales as sale join public.sale_items as item on item.business_id = p_business_id and item.sale_id = sale.id
    where v_finance_enabled group by 1
  )
  select jsonb_build_object(
    'business_id', p_business_id, 'start_date', p_start_date, 'end_date', p_end_date, 'timezone', v_timezone,
    'sales', case when v_sales_enabled then jsonb_build_object(
      'enabled', true,
      'daily_trend', coalesce((select jsonb_agg(jsonb_build_object('date', days.local_date, 'recorded_sales', coalesce(sales.recorded_sales, 0)::numeric(19,4)::text, 'sale_count', coalesce(sales.sale_count, 0)::bigint) order by days.local_date) from days left join sales_by_day as sales on sales.local_date = days.local_date), '[]'::jsonb),
      'top_products_by_revenue', coalesce((select jsonb_agg(jsonb_build_object('product_id', product.product_id, 'product_name', product.product_name, 'product_sku', product.product_sku, 'units_sold', product.units_sold::text, 'recorded_sales', product.recorded_sales::text) order by product.recorded_sales desc, product.product_name, product.product_id) from (select * from product_totals order by recorded_sales desc, product_name, product_id limit 10) as product), '[]'::jsonb),
      'top_products_by_units', coalesce((select jsonb_agg(jsonb_build_object('product_id', product.product_id, 'product_name', product.product_name, 'product_sku', product.product_sku, 'units_sold', product.units_sold::text, 'recorded_sales', product.recorded_sales::text) order by product.units_sold desc, product.product_name, product.product_id) from (select * from product_totals order by units_sold desc, product_name, product_id limit 10) as product), '[]'::jsonb)
    ) else jsonb_build_object('enabled', false, 'daily_trend', '[]'::jsonb, 'top_products_by_revenue', '[]'::jsonb, 'top_products_by_units', '[]'::jsonb) end,
    'purchasing', jsonb_build_object('enabled', v_purchasing_enabled, 'available', v_purchasing_available, 'daily_trend', case when v_purchasing_available then coalesce((select jsonb_agg(jsonb_build_object('date', days.local_date, 'purchase_receipts', coalesce(purchases.purchase_receipts, 0)::numeric(19,4)::text, 'receipt_count', coalesce(purchases.receipt_count, 0)::bigint) order by days.local_date) from days left join purchases_by_day as purchases on purchases.local_date = days.local_date), '[]'::jsonb) else '[]'::jsonb end),
    'finance', jsonb_build_object('enabled', v_finance_enabled, 'daily_trend', case when v_finance_enabled then coalesce((select jsonb_agg(jsonb_build_object('date', days.local_date, 'estimated_gross_profit', case when coalesce(financial.sale_item_count, 0) = 0 or coalesce(financial.missing_cost_count, 0) > 0 then null else financial.gross_profit::text end, 'operating_expenses', coalesce(expenses.operating_expenses, 0)::numeric(19,4)::text, 'estimated_net_profit', case when coalesce(financial.sale_item_count, 0) = 0 or coalesce(financial.missing_cost_count, 0) > 0 then null else (financial.gross_profit - coalesce(expenses.operating_expenses, 0))::numeric(19,4)::text end, 'cost_coverage_complete', coalesce(financial.sale_item_count, 0) = 0 or coalesce(financial.missing_cost_count, 0) = 0) order by days.local_date) from days left join financial_by_day as financial on financial.local_date = days.local_date left join selected_expenses as expenses on expenses.expense_date = days.local_date), '[]'::jsonb) else '[]'::jsonb end)
  ) into v_result;
  return v_result;
end;
$$;

revoke all on function public.get_analytics_workspace(uuid, date, date) from public, anon, authenticated;
grant execute on function public.get_analytics_workspace(uuid, date, date) to authenticated;

comment on function public.get_analytics_workspace(uuid, date, date) is
  'Bounded business-local Analytics trends for enabled Sales, Purchasing, and authorized Finance modules. Exact numeric values are returned as decimal strings.';

-- StockPilot Phase 14: bounded operational reports.

create or replace function public.get_report(
  p_business_id uuid,
  p_report_type text,
  p_start_date date,
  p_end_date date,
  p_page integer default 1,
  p_page_size integer default 50
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role public.business_role;
  v_timezone text;
  v_start timestamptz;
  v_end timestamptz;
  v_today date;
  v_total bigint;
  v_summary jsonb;
  v_rows jsonb;
  v_financial record;
begin
  if (select auth.uid()) is null or (select auth.role()) <> 'authenticated' then
    raise exception 'An authenticated user is required' using errcode = '42501';
  end if;
  if p_report_type not in ('inventory', 'inventory_movements', 'sales', 'purchasing', 'expenses') then
    raise exception 'Unsupported report type' using errcode = '22023';
  end if;
  if p_start_date is null or p_end_date is null or p_start_date > p_end_date
     or p_page is null or p_page < 1
     or p_page_size is null or p_page_size < 1 or p_page_size > 100 then
    raise exception 'A valid date range and a bounded page are required'
      using errcode = '22023';
  end if;

  v_role := private.active_business_role(p_business_id);
  if v_role is null then raise exception 'Business is unavailable' using errcode = '42501'; end if;
  select business.timezone into v_timezone from public.businesses as business where business.id = p_business_id;
  v_today := (statement_timestamp() at time zone v_timezone)::date;
  if p_end_date > v_today then raise exception 'Report dates cannot be in the future' using errcode = '22023'; end if;
  v_start := p_start_date::timestamp at time zone v_timezone;
  v_end := (p_end_date + 1)::timestamp at time zone v_timezone;

  if p_report_type in ('sales', 'purchasing') and v_role not in ('owner', 'manager', 'employee') then
    raise exception 'This report is not available for your role' using errcode = '42501';
  end if;
  if p_report_type = 'sales' and not exists (select 1 from public.business_modules where business_id = p_business_id and module = 'sales' and enabled) then
    raise exception 'Sales is not enabled for this business' using errcode = '42501';
  end if;
  if p_report_type = 'purchasing' and not exists (select 1 from public.business_modules where business_id = p_business_id and module = 'purchasing' and enabled) then
    raise exception 'Purchasing is not enabled for this business' using errcode = '42501';
  end if;
  if p_report_type = 'expenses' and not private.has_finance_access(p_business_id) then
    raise exception 'Finance access is required' using errcode = '42501';
  end if;

  if p_report_type = 'inventory' then
    select count(*) into v_total from public.products where business_id = p_business_id and is_active;
    select jsonb_build_object(
      'activeProducts', count(*)::bigint,
      'lowStockProducts', count(*) filter (where current_quantity > 0 and low_stock_threshold > 0 and current_quantity <= low_stock_threshold)::bigint,
      'outOfStockProducts', count(*) filter (where current_quantity = 0)::bigint,
      'inventoryValue', case when count(*) filter (where cost_source = 'unknown') = 0 then coalesce(sum(current_quantity * cost_price), 0)::numeric(30,4)::text else null end
    ) into v_summary from public.products where business_id = p_business_id and is_active;
    select coalesce(jsonb_agg(jsonb_build_object(
      'product', product.name, 'sku', product.sku, 'category', category.name,
      'currentQuantity', product.current_quantity::text, 'lowStockThreshold', product.low_stock_threshold::text,
      'status', case when product.current_quantity = 0 then 'OUT_OF_STOCK' when product.low_stock_threshold > 0 and product.current_quantity <= product.low_stock_threshold then 'LOW_STOCK' else 'IN_STOCK' end,
      'costPrice', case when product.cost_source = 'unknown' then null else product.cost_price::text end
    ) order by lower(product.name), product.id), '[]'::jsonb) into v_rows
    from (select * from public.products where business_id = p_business_id and is_active order by lower(name), id limit p_page_size offset ((p_page - 1) * p_page_size)) product
    left join public.categories category on category.business_id = p_business_id and category.id = product.category_id;
  elsif p_report_type = 'inventory_movements' then
    select count(*) into v_total from public.inventory_movements where business_id = p_business_id and created_at >= v_start and created_at < v_end;
    select jsonb_build_object('movementCount', v_total, 'netQuantityChange', coalesce(sum(quantity), 0)::numeric(30,3)::text)
      into v_summary from public.inventory_movements where business_id = p_business_id and created_at >= v_start and created_at < v_end;
    select coalesce(jsonb_agg(jsonb_build_object(
      'date', movement.created_at, 'product', product.name, 'sku', product.sku,
      'movementType', movement.movement_type, 'quantityChange', movement.quantity::text,
      'resultingQuantity', movement.quantity_after::text, 'source', movement.source_type
    ) order by movement.created_at desc, movement.id), '[]'::jsonb) into v_rows
    from (select * from public.inventory_movements where business_id = p_business_id and created_at >= v_start and created_at < v_end order by created_at desc, id limit p_page_size offset ((p_page - 1) * p_page_size)) movement
    join public.products product on product.business_id = p_business_id and product.id = movement.product_id;
  elsif p_report_type = 'sales' then
    select count(*) into v_total from public.sales where business_id = p_business_id and sold_at >= v_start and sold_at < v_end;
    select jsonb_build_object('recordedSales', coalesce(sum(total), 0)::numeric(19,4)::text, 'saleCount', count(*)::bigint, 'unitsSold', coalesce((select sum(item.quantity) from public.sales sale join public.sale_items item on item.business_id = p_business_id and item.sale_id = sale.id where sale.business_id = p_business_id and sale.sold_at >= v_start and sale.sold_at < v_end), 0)::numeric(30,3)::text)
      into v_summary from public.sales where business_id = p_business_id and sold_at >= v_start and sold_at < v_end;
    select coalesce(jsonb_agg(jsonb_build_object('date', sale.sold_at, 'reference', sale.sale_reference, 'itemCount', (select count(*) from public.sale_items item where item.business_id = p_business_id and item.sale_id = sale.id), 'recordedTotal', sale.total::text) order by sale.sold_at desc, sale.id), '[]'::jsonb) into v_rows
    from (select * from public.sales where business_id = p_business_id and sold_at >= v_start and sold_at < v_end order by sold_at desc, id limit p_page_size offset ((p_page - 1) * p_page_size)) sale;
  elsif p_report_type = 'purchasing' then
    select count(*) into v_total from public.purchases where business_id = p_business_id and received_at >= v_start and received_at < v_end;
    select jsonb_build_object('recordedPurchasing', coalesce(sum(total), 0)::numeric(19,4)::text, 'purchaseCount', count(*)::bigint, 'unitsReceived', coalesce((select sum(item.quantity) from public.purchases purchase join public.purchase_items item on item.business_id = p_business_id and item.purchase_id = purchase.id where purchase.business_id = p_business_id and purchase.received_at >= v_start and purchase.received_at < v_end), 0)::numeric(30,3)::text)
      into v_summary from public.purchases where business_id = p_business_id and received_at >= v_start and received_at < v_end;
    select coalesce(jsonb_agg(jsonb_build_object('date', purchase.received_at, 'reference', purchase.purchase_reference, 'supplier', purchase.supplier_name, 'itemCount', (select count(*) from public.purchase_items item where item.business_id = p_business_id and item.purchase_id = purchase.id), 'recordedTotal', purchase.total::text) order by purchase.received_at desc, purchase.id), '[]'::jsonb) into v_rows
    from (select * from public.purchases where business_id = p_business_id and received_at >= v_start and received_at < v_end order by received_at desc, id limit p_page_size offset ((p_page - 1) * p_page_size)) purchase;
  else
    select * into v_financial from public.get_financial_summary(p_business_id, p_start_date, p_end_date);
    v_total := v_financial.sale_count + (select count(*) from public.expenses where business_id = p_business_id and expense_date between p_start_date and p_end_date);
    v_summary := jsonb_build_object('recordedSales', v_financial.recorded_sales::text, 'estimatedGrossProfit', case when v_financial.estimated_gross_profit is null then null else v_financial.estimated_gross_profit::text end, 'estimatedNetProfit', case when v_financial.estimated_net_profit is null then null else v_financial.estimated_net_profit::text end, 'operatingExpenses', v_financial.operating_expenses::text, 'costCoverageComplete', v_financial.cost_coverage_complete, 'limitations', jsonb_build_array('Profit figures are estimates, not accounting statements.', 'Estimated cost coverage is based on recorded sale-item cost basis.'));
    select coalesce(jsonb_agg(jsonb_build_object('date', expense.expense_date, 'category', category.name, 'description', expense.description, 'amount', expense.amount::text, 'status', case when expense.voided then 'VOIDED' else 'RECORDED' end) order by expense.expense_date desc, expense.id), '[]'::jsonb) into v_rows
    from (select * from public.expenses where business_id = p_business_id and expense_date between p_start_date and p_end_date order by expense_date desc, id limit p_page_size offset ((p_page - 1) * p_page_size)) expense
    join public.expense_categories category on category.business_id = p_business_id and category.id = expense.category_id;
  end if;

  return jsonb_build_object('schemaVersion', 1, 'businessId', p_business_id, 'reportType', p_report_type, 'startDate', p_start_date, 'endDate', p_end_date, 'timezone', v_timezone, 'page', p_page, 'pageSize', p_page_size, 'totalRows', v_total, 'summary', coalesce(v_summary, '{}'::jsonb), 'rows', coalesce(v_rows, '[]'::jsonb));
end;
$$;

revoke all on function public.get_report(uuid, text, date, date, integer, integer) from public, anon, authenticated;
grant execute on function public.get_report(uuid, text, date, date, integer, integer) to authenticated;

comment on function public.get_report(uuid,text,date,date,integer,integer) is
  'Bounded, business-local operational report contract. Dates are inclusive, exact numeric values are strings, and Finance uses existing estimated-profit semantics.';

-- Additive Analyst custom-range overload. The existing two-argument function
-- remains the canonical implementation for its established period keys.
create or replace function public.get_ai_analyst_context(
  p_business_id uuid,
  p_period text,
  p_start_date date,
  p_end_date date
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_role public.business_role;
  v_timezone text;
  v_currency text;
  v_today date;
  v_overview jsonb;
  v_sales_enabled boolean;
  v_purchasing_enabled boolean;
  v_expenses_enabled boolean;
  v_smart_insights_enabled boolean;
  v_ai_analyst_enabled boolean;
  v_inventory_attention jsonb;
  v_inventory_attention_count bigint;
  v_finance record;
  v_finance_context jsonb;
  v_smart_inventory_context jsonb;
  v_limitations jsonb := '[]'::jsonb;
begin
  if (select auth.uid()) is null or (select auth.role()) <> 'authenticated' then raise exception 'An authenticated user is required' using errcode = '42501'; end if;
  if p_business_id is null then raise exception 'A business is required' using errcode = '22023'; end if;
  v_role := private.active_business_role(p_business_id);
  if v_role is null then raise exception 'Business is unavailable' using errcode = '42501'; end if;
  if v_role not in ('owner', 'manager') then raise exception 'AI Analyst access is required' using errcode = '42501'; end if;
  select business.timezone, business.currency into v_timezone, v_currency from public.businesses as business where business.id = p_business_id;
  select coalesce(bool_or(module.enabled) filter (where module.module = 'sales'), false), coalesce(bool_or(module.enabled) filter (where module.module = 'purchasing'), false), coalesce(bool_or(module.enabled) filter (where module.module = 'expenses'), false), coalesce(bool_or(module.enabled) filter (where module.module = 'smart_insights'), false), coalesce(bool_or(module.enabled) filter (where module.module = 'ai_analyst'), false)
  into v_sales_enabled, v_purchasing_enabled, v_expenses_enabled, v_smart_insights_enabled, v_ai_analyst_enabled from public.business_modules as module where module.business_id = p_business_id;
  if not v_ai_analyst_enabled then raise exception 'AI Analyst is not enabled for this business' using errcode = '42501'; end if;
  if p_period <> 'CUSTOM' or p_start_date is null or p_end_date is null or p_start_date > p_end_date then raise exception 'A valid custom Analyst date range is required' using errcode = '22023'; end if;
  v_today := (statement_timestamp() at time zone v_timezone)::date;
  if p_end_date > v_today then raise exception 'A valid custom Analyst date range is required' using errcode = '22023'; end if;

  v_overview := public.get_business_overview(p_business_id, p_start_date, p_end_date);
  select count(*)::bigint into v_inventory_attention_count from public.products as product where product.business_id = p_business_id and product.is_active and (product.current_quantity = 0 or (product.current_quantity > 0 and product.current_quantity <= product.low_stock_threshold));
  select coalesce(jsonb_agg(jsonb_build_object('productName', selected.name, 'productSku', selected.sku, 'currentQuantity', selected.current_quantity::text, 'lowStockThreshold', selected.low_stock_threshold::text, 'stockState', selected.stock_state) order by selected.stock_priority, lower(selected.name), selected.name, selected.id), '[]'::jsonb) into v_inventory_attention
  from (select product.id, product.name, product.sku, product.current_quantity, product.low_stock_threshold, case when product.current_quantity = 0 then 'OUT_OF_STOCK' else 'LOW_STOCK' end as stock_state, case when product.current_quantity = 0 then 0 else 1 end as stock_priority from public.products as product where product.business_id = p_business_id and product.is_active and (product.current_quantity = 0 or (product.current_quantity > 0 and product.current_quantity <= product.low_stock_threshold)) order by stock_priority, lower(product.name), product.name, product.id limit 20) as selected;

  if v_expenses_enabled then
    select * into v_finance from public.get_financial_summary(p_business_id, p_start_date, p_end_date);
    v_finance_context := jsonb_build_object('availability', 'AVAILABLE', 'facts', jsonb_build_object('recordedSales', v_finance.recorded_sales::text, 'saleCount', v_finance.sale_count, 'saleItemCount', v_finance.sale_item_count, 'costedSaleItemCount', v_finance.costed_sale_item_count, 'missingCostSaleItemCount', v_finance.missing_cost_sale_item_count, 'costCoverageComplete', v_finance.cost_coverage_complete, 'estimatedProductCost', v_finance.estimated_product_cost::text, 'estimatedGrossProfit', v_finance.estimated_gross_profit::text, 'estimatedGrossMargin', v_finance.estimated_gross_margin::text, 'operatingExpenses', v_finance.operating_expenses::text, 'estimatedNetProfit', v_finance.estimated_net_profit::text, 'estimatedNetMargin', v_finance.estimated_net_margin::text));
    if not v_finance.cost_coverage_complete then v_limitations := v_limitations || jsonb_build_array(jsonb_build_object('code', 'FINANCE_COST_COVERAGE_INCOMPLETE', 'context', 'finance')); end if;
  else
    v_finance_context := jsonb_build_object('availability', 'MODULE_DISABLED', 'facts', null);
    v_limitations := v_limitations || jsonb_build_array(jsonb_build_object('code', 'FINANCE_MODULE_DISABLED', 'context', 'finance'));
  end if;
  if v_smart_insights_enabled then
    v_smart_inventory_context := public.get_smart_inventory_snapshot(p_business_id, 1, 15);
    v_smart_inventory_context := jsonb_build_object('availability', 'AVAILABLE', 'window', v_smart_inventory_context -> 'window', 'selection', jsonb_build_object('limit', 15, 'ordering', 'PRODUCT_NAME', 'totalActiveProducts', (v_smart_inventory_context -> 'pagination' ->> 'total_items')::bigint, 'truncated', (v_smart_inventory_context -> 'pagination' ->> 'total_items')::bigint > 15), 'products', coalesce((select jsonb_agg((product - 'product_id') order by lower(product ->> 'product_name'), product ->> 'product_name') from jsonb_array_elements(v_smart_inventory_context -> 'products') as product), '[]'::jsonb));
  else
    v_smart_inventory_context := jsonb_build_object('availability', 'MODULE_DISABLED', 'window', null, 'selection', jsonb_build_object('limit', 15, 'ordering', 'PRODUCT_NAME'), 'products', '[]'::jsonb);
    v_limitations := v_limitations || jsonb_build_array(jsonb_build_object('code', 'SMART_INVENTORY_MODULE_DISABLED', 'context', 'smartInventory'));
  end if;
  if not v_sales_enabled then v_limitations := v_limitations || jsonb_build_array(jsonb_build_object('code', 'SALES_MODULE_DISABLED', 'context', 'sales')); end if;
  if not v_purchasing_enabled then v_limitations := v_limitations || jsonb_build_array(jsonb_build_object('code', 'PURCHASING_MODULE_DISABLED', 'context', 'purchasing')); end if;

  return jsonb_build_object('schemaVersion', 1, 'period', jsonb_build_object('key', 'CUSTOM', 'startDate', p_start_date, 'endDate', p_end_date, 'asOfBusinessDate', v_today, 'timezone', v_timezone, 'currentPartialDateExcluded', false), 'business', jsonb_build_object('currency', v_currency, 'timezone', v_timezone), 'modules', jsonb_build_object('inventory', jsonb_build_object('availability', 'AVAILABLE'), 'sales', jsonb_build_object('availability', case when v_sales_enabled then 'AVAILABLE' else 'MODULE_DISABLED' end), 'purchasing', jsonb_build_object('availability', case when v_purchasing_enabled then 'AVAILABLE' else 'MODULE_DISABLED' end), 'finance', jsonb_build_object('availability', case when v_expenses_enabled then 'AVAILABLE' else 'MODULE_DISABLED' end), 'smartInventory', jsonb_build_object('availability', case when v_smart_insights_enabled then 'AVAILABLE' else 'MODULE_DISABLED' end)), 'inventory', jsonb_build_object('availability', 'AVAILABLE', 'currentState', v_overview -> 'inventory', 'attention', jsonb_build_object('limit', 20, 'totalProducts', v_inventory_attention_count, 'truncated', v_inventory_attention_count > 20, 'ordering', 'OUT_OF_STOCK_THEN_LOW_STOCK', 'products', v_inventory_attention)), 'sales', case when v_sales_enabled then jsonb_build_object('availability', 'AVAILABLE', 'facts', (v_overview -> 'sales') - 'enabled' || jsonb_build_object('top_products_by_units_sold', coalesce((select jsonb_agg(product - 'product_id' order by ordinal) from jsonb_array_elements(v_overview -> 'sales' -> 'top_products_by_units_sold') with ordinality as products(product, ordinal)), '[]'::jsonb)), 'bounds', jsonb_build_object('topProductsLimit', 5, 'trendPointLimit', 120)) else jsonb_build_object('availability', 'MODULE_DISABLED', 'facts', null) end, 'purchasing', case when v_purchasing_enabled then jsonb_build_object('availability', 'AVAILABLE', 'facts', (v_overview -> 'purchasing') - 'enabled' - 'available') else jsonb_build_object('availability', 'MODULE_DISABLED', 'facts', null) end, 'finance', v_finance_context, 'smartInventory', v_smart_inventory_context, 'limitations', v_limitations);
end;
$$;

revoke all on function public.get_ai_analyst_context(uuid, text, date, date) from public, anon, authenticated;
grant execute on function public.get_ai_analyst_context(uuid, text, date, date) to authenticated;

