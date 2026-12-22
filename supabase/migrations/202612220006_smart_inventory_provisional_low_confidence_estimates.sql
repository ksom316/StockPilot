-- Allow provisional stock-days calculations from limited eligible sales or the
-- product's first partial month, while keeping the three-date reliability threshold.

create or replace function public.get_smart_inventory_snapshot(
  p_business_id uuid,
  p_page integer default 1,
  p_page_size integer default 50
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
  v_as_of_date date;
  v_window_start_date date;
  v_window_start timestamptz;
  v_window_end timestamptz;
  v_smart_insights_enabled boolean;
  v_sales_enabled boolean;
  v_sales_observable_from timestamptz;
  v_restock_warning_days integer := 7;
  v_sales_window_months integer := 1;
  v_total_items bigint;
  v_total_pages bigint;
  v_products jsonb;
begin
  if (select auth.uid()) is null or (select auth.role()) <> 'authenticated' then
    raise exception 'An authenticated user is required' using errcode = '42501';
  end if;

  if p_business_id is null then
    raise exception 'A business is required' using errcode = '22023';
  end if;

  if p_page is null or p_page < 1 or p_page_size is null or p_page_size < 1 or p_page_size > 100 then
    raise exception 'Page must be at least 1 and page size must be between 1 and 100'
      using errcode = '22023';
  end if;

  v_role := private.active_business_role(p_business_id);
  if v_role is null then
    raise exception 'Business is unavailable' using errcode = '42501';
  end if;
  if v_role not in ('owner', 'manager', 'employee') then
    raise exception 'Smart Inventory access is required' using errcode = '42501';
  end if;

  select business.timezone
  into v_timezone
  from public.businesses as business
  where business.id = p_business_id;

  select
    coalesce(bool_or(module.enabled) filter (where module.module = 'smart_insights'), false),
    coalesce(bool_or(module.enabled) filter (where module.module = 'sales'), false),
    max(module.updated_at) filter (where module.module = 'sales')
  into v_smart_insights_enabled, v_sales_enabled, v_sales_observable_from
  from public.business_modules as module
  where module.business_id = p_business_id;

  select settings.restock_warning_days into v_restock_warning_days
  from public.smart_inventory_settings as settings
  where settings.business_id = p_business_id;
  v_restock_warning_days := coalesce(v_restock_warning_days, 7);

  select settings.sales_window_months into v_sales_window_months
  from public.smart_inventory_settings as settings
  where settings.business_id = p_business_id;
  v_sales_window_months := coalesce(v_sales_window_months, 1);

  if not v_smart_insights_enabled then
    raise exception 'Smart Inventory is not enabled for this business' using errcode = '42501';
  end if;

  -- The window contains whole, completed business-local calendar months.
  -- The current partial month is excluded; the end boundary is the first day of this month.
  v_as_of_date := date_trunc('month', statement_timestamp() at time zone v_timezone)::date;
  v_window_start_date := (v_as_of_date - make_interval(months => v_sales_window_months))::date;
  v_window_start := v_window_start_date::timestamp at time zone v_timezone;
  v_window_end := v_as_of_date::timestamp at time zone v_timezone;
  select count(*)::bigint
  into v_total_items
  from public.products as product
  where product.business_id = p_business_id
    and product.is_active;

  v_total_pages := case
    when v_total_items = 0 then 0
    else ceil(v_total_items::numeric / p_page_size)::bigint
  end;

  with paged_products as materialized (
    select product.id, product.name, product.sku, product.current_quantity,
      product.low_stock_threshold, product.created_at
    from public.products as product
    where product.business_id = p_business_id
      and product.is_active
    order by lower(product.name), product.name, product.id
    limit p_page_size
    offset ((p_page - 1)::bigint * p_page_size)::bigint
  ),
  selected_sales as materialized (
    select sale.id, sale.sold_at
    from public.sales as sale
    where v_sales_enabled
      and sale.business_id = p_business_id
      and sale.sold_at >= v_window_start
      and sale.sold_at < v_window_end
  ),
  movements_by_product as (
    select movement.product_id,
      count(*)::bigint as movement_count,
      sum(movement.quantity)::numeric as net_movement_quantity
    from public.inventory_movements as movement
    join paged_products as product on product.id = movement.product_id
    where movement.business_id = p_business_id
      and movement.created_at >= v_window_start
      and movement.created_at < v_window_end
    group by movement.product_id
  ),
  product_dates as (
    select product.*,
      product.created_at at time zone v_timezone as product_local_created_at
    from paged_products as product
  ),
  product_eligibility as (
    select product_dates.*,
      case
        when product_local_created_at =
          date_trunc('month', product_local_created_at)
        then product_local_created_at::date
        else (
          date_trunc('month', product_local_created_at)
          + interval '1 month'
        )::date
      end as product_observable_start
    from product_dates
  ),
  sales_eligibility as (
    select product_eligibility.*,
      case
        when v_sales_observable_from is null then null
        when (v_sales_observable_from at time zone v_timezone) =
          date_trunc('month', v_sales_observable_from at time zone v_timezone)
        then (v_sales_observable_from at time zone v_timezone)::date
        else (
          date_trunc('month', v_sales_observable_from at time zone v_timezone)
          + interval '1 month'
        )::date
      end as sales_module_observable_start
    from product_eligibility
  ),
  eligible_starts as (
    select sales_eligibility.*,
      greatest(
        v_window_start_date,
        product_observable_start
      ) as inventory_observable_start,
      case
        when v_sales_enabled and sales_module_observable_start is not null
        then greatest(
          v_window_start_date,
          product_observable_start,
          sales_module_observable_start
        )
        else null
      end as sales_observable_start
    from sales_eligibility
  ),
  sales_by_product as (
    select item.product_id,
      -- Keep the displayed recorded-sales total independent of the Sales
      -- module's current observation boundary. Existing transactions remain
      -- visible, but only eligible transactions feed the provisional estimate.
      sum(item.inventory_quantity) filter (
        -- Keep every sale made after this product was created visible in the
        -- selected window, including its first partial calendar month.
        where sale.sold_at >= product.created_at
      )::numeric as recorded_sales_quantity,
      sum(item.inventory_quantity) filter (
        where product.sales_observable_start is not null
          and sale.sold_at >= product.sales_observable_start::timestamp at time zone v_timezone
      )::numeric as estimate_sales_quantity,
      count(distinct (sale.sold_at at time zone v_timezone)::date) filter (
        where product.sales_observable_start is not null
          and sale.sold_at >= product.sales_observable_start::timestamp at time zone v_timezone
      )::integer as distinct_sale_dates,
      -- Keep a separate fallback for the product's first partial month. It
      -- starts at the exact product/Sales activation timestamps, not at an
      -- earlier or disabled period. It is only used when no full-month
      -- eligible sales are available.
      sum(item.inventory_quantity) filter (
        where v_sales_observable_from is not null
          and sale.sold_at >= greatest(product.created_at, v_sales_observable_from)
      )::numeric as provisional_sales_quantity,
      count(distinct (sale.sold_at at time zone v_timezone)::date) filter (
        where v_sales_observable_from is not null
          and sale.sold_at >= greatest(product.created_at, v_sales_observable_from)
      )::integer as provisional_sale_dates,
      min((sale.sold_at at time zone v_timezone)::date) filter (
        where v_sales_observable_from is not null
          and sale.sold_at >= greatest(product.created_at, v_sales_observable_from)
      ) as provisional_first_sale_date,
      max((sale.sold_at at time zone v_timezone)::date) filter (
        where v_sales_observable_from is not null
          and sale.sold_at >= greatest(product.created_at, v_sales_observable_from)
      ) as provisional_last_sale_date
    from eligible_starts as product
    -- Include the entire configured window here. Recorded totals and estimate
    -- eligibility have different lower bounds and are filtered independently
    -- below; restricting this join to inventory_observable_start would hide
    -- legitimate sales from a product's first partial calendar month.
    join selected_sales as sale
      on sale.sold_at < v_window_end
    join public.sale_items as item
      on item.business_id = p_business_id
     and item.sale_id = sale.id
     and item.product_id = product.id
    group by item.product_id
  ),
  facts as (
    select product.*,
      coalesce(sales.recorded_sales_quantity, 0.000::numeric)
        as recorded_sales_quantity,
      coalesce(sales.estimate_sales_quantity, 0.000::numeric)
        as estimate_sales_quantity,
      coalesce(sales.distinct_sale_dates, 0)::integer
        as distinct_sale_dates,
      coalesce(sales.provisional_sales_quantity, 0.000::numeric)
        as provisional_sales_quantity,
      coalesce(sales.provisional_sale_dates, 0)::integer
        as provisional_sale_dates,
      sales.provisional_first_sale_date,
      sales.provisional_last_sale_date,
      coalesce(movements.movement_count, 0)::bigint
        as movement_count,
      coalesce(movements.net_movement_quantity, 0.000::numeric)
        as net_movement_quantity,
      greatest(0, least(
        v_sales_window_months,
        (
          (extract(year from v_as_of_date)::integer
            - extract(year from inventory_observable_start)::integer) * 12
          + extract(month from v_as_of_date)::integer
          - extract(month from inventory_observable_start)::integer
        )
      ))::integer as inventory_eligible_months,
      case
        when v_sales_enabled and sales_observable_start is not null
        then greatest(0, least(
          v_sales_window_months,
          (
            (extract(year from v_as_of_date)::integer
              - extract(year from sales_observable_start)::integer) * 12
            + extract(month from v_as_of_date)::integer
            - extract(month from sales_observable_start)::integer
          )
        ))::integer
        else 0
      end as sales_eligible_months,
      greatest(0, v_as_of_date - sales_observable_start)::integer as sales_observation_days
    from eligible_starts as product
    left join sales_by_product as sales
      on sales.product_id = product.id
    left join movements_by_product as movements
      on movements.product_id = product.id
  ),
  estimate_facts as (
    select facts.*,
      case when facts.estimate_sales_quantity > 0
        then facts.estimate_sales_quantity
        else facts.provisional_sales_quantity
      end as basis_sales_quantity,
      case when facts.estimate_sales_quantity > 0
        then facts.distinct_sale_dates
        else facts.provisional_sale_dates
      end as basis_sale_dates,
      case when facts.estimate_sales_quantity > 0
        then 'ELIGIBLE_HISTORY'
        when facts.provisional_sales_quantity > 0
          then 'RECORDED_SALES_FALLBACK'
        else null
      end as estimate_basis,
      case when facts.estimate_sales_quantity > 0
        then (
          select min((sale.sold_at at time zone v_timezone)::date)
          from selected_sales as sale
          join public.sale_items as item
            on item.business_id = p_business_id
           and item.sale_id = sale.id
           and item.product_id = facts.id
          where sale.sold_at >= facts.sales_observable_start::timestamp at time zone v_timezone
        )
        else facts.provisional_first_sale_date
      end as basis_first_sale_date,
      case when facts.estimate_sales_quantity > 0
        then (
          select max((sale.sold_at at time zone v_timezone)::date)
          from selected_sales as sale
          join public.sale_items as item
            on item.business_id = p_business_id
           and item.sale_id = sale.id
           and item.product_id = facts.id
          where sale.sold_at >= facts.sales_observable_start::timestamp at time zone v_timezone
        )
        else facts.provisional_last_sale_date
      end as basis_last_sale_date
    from facts
  )
  select coalesce(jsonb_agg(
    jsonb_build_object(
      'product_id', fact.id,
      'product_name', fact.name,
      'product_sku', fact.sku,
      'stock', jsonb_build_object(
        'current_quantity', fact.current_quantity::text,
        'low_stock_threshold', fact.low_stock_threshold::text,
        'state', case
          when fact.current_quantity = 0 then 'OUT_OF_STOCK'
          when fact.current_quantity > 0 and fact.current_quantity <= fact.low_stock_threshold then 'LOW_STOCK'
          else 'IN_STOCK'
        end,
        'reorder_attention', fact.current_quantity = 0
          or (fact.current_quantity > 0 and fact.current_quantity <= fact.low_stock_threshold)
          or (v_sales_enabled and fact.sales_eligible_months > 0
            and fact.distinct_sale_dates >= 3 and fact.estimate_sales_quantity > 0
            and fact.current_quantity > 0
            and ((fact.current_quantity * fact.sales_observation_days::numeric) / fact.estimate_sales_quantity) <= v_restock_warning_days)
      ),
      'sales_observation', jsonb_build_object(
        'enabled', v_sales_enabled,
        'eligible_months', fact.sales_eligible_months,
        'complete_window', v_sales_enabled and fact.sales_eligible_months = v_sales_window_months,
        'context_code', case
          when not v_sales_enabled then 'SALES_DISABLED'
          when fact.sales_eligible_months = 0
            and fact.recorded_sales_quantity > 0 then 'NO_ELIGIBLE_SALES'
          when fact.sales_eligible_months = 0 then 'INSUFFICIENT_HISTORY'
          when fact.recorded_sales_quantity = 0 then 'NO_RECORDED_SALES'
          when fact.estimate_sales_quantity = 0 then 'NO_ELIGIBLE_SALES'
          else 'RECORDED_SALES_OBSERVED'
        end,
        'recorded_sales_quantity', case when v_sales_enabled then fact.recorded_sales_quantity::text else null end,
        'distinct_sale_dates', case when v_sales_enabled then fact.distinct_sale_dates else null end,
        'average_recorded_quantity_per_day', case
          when v_sales_enabled and fact.sales_eligible_months > 0 and fact.estimate_sales_quantity > 0
            then (fact.estimate_sales_quantity / fact.sales_observation_days::numeric)::text
          else null
        end
      ),
      'days_of_stock', jsonb_build_object(
        'status', case
          when v_sales_enabled and fact.sales_eligible_months > 0
            and fact.distinct_sale_dates >= 3 and fact.estimate_sales_quantity > 0
            and fact.current_quantity > 0 then 'ESTIMATE_AVAILABLE'
          when v_sales_enabled and fact.current_quantity > 0
            and fact.basis_sales_quantity > 0 and fact.basis_sale_dates > 0
            then 'PROVISIONAL_ESTIMATE'
          else 'DAYS_ESTIMATE_UNAVAILABLE'
        end,
        'unavailable_reason', case
          when not v_sales_enabled then 'SALES_DISABLED'
          when fact.current_quantity = 0 then 'OUT_OF_STOCK'
          when fact.basis_sales_quantity = 0 then
            case when fact.sales_eligible_months = 0 then 'INSUFFICIENT_HISTORY' else 'ZERO_RECORDED_SALES' end
          else null
        end,
        'estimate_basis', fact.estimate_basis,
        'basis_sale_dates', fact.basis_sale_dates,
        -- Established estimates retain the full observation-period rate.
        -- Provisional estimates use the elapsed calendar span between the
        -- first and last available sale dates (one day for a single sale date).
        'estimated_days', case
          when v_sales_enabled and fact.sales_eligible_months > 0
            and fact.distinct_sale_dates >= 3 and fact.estimate_sales_quantity > 0
            and fact.current_quantity > 0
            then ((fact.current_quantity * fact.sales_observation_days::numeric) / fact.estimate_sales_quantity)::text
          when v_sales_enabled and fact.current_quantity > 0
            and fact.basis_sales_quantity > 0 and fact.basis_sale_dates > 0
            and fact.basis_first_sale_date is not null and fact.basis_last_sale_date is not null
            then ((fact.current_quantity
              * greatest(1, fact.basis_last_sale_date - fact.basis_first_sale_date + 1)::numeric)
              / fact.basis_sales_quantity)::text
          else null
        end
      ),
      'inventory_movement_observation', jsonb_build_object(
        'eligible_months', fact.inventory_eligible_months,
        'complete_window', fact.inventory_eligible_months = v_sales_window_months,
        'context_code', case
          when fact.inventory_eligible_months < v_sales_window_months then 'INSUFFICIENT_HISTORY'
          when fact.movement_count > 0 then 'RECORDED_INVENTORY_MOVEMENTS_OBSERVED'
          when fact.current_quantity > 0 then 'NO_RECORDED_INVENTORY_MOVEMENTS'
          else 'NO_MOVEMENT_ATTENTION_UNAVAILABLE'
        end,
        'movement_count', fact.movement_count,
        'net_movement_quantity', fact.net_movement_quantity::text
      )
    ) order by lower(fact.name), fact.name, fact.id
  ), '[]'::jsonb)
  into v_products
  from estimate_facts as fact;

  return jsonb_build_object(
    'business_id', p_business_id,
    'timezone', v_timezone,
    'as_of_date', v_as_of_date,
    'window', jsonb_build_object(
      'start_date', v_window_start_date,
      'end_date_exclusive', v_as_of_date,
      'completed_business_months', v_sales_window_months
    ),
    'restock_warning_days', v_restock_warning_days,
    'sales_window_months', v_sales_window_months,
    'modules', jsonb_build_object(
      'smart_insights_enabled', true,
      'sales_enabled', v_sales_enabled
    ),
    'pagination', jsonb_build_object(
      'page', p_page,
      'page_size', p_page_size,
      'total_items', v_total_items,
      'total_pages', v_total_pages
    ),
    'products', v_products
  );
end;
$$;

revoke all on function public.get_smart_inventory_snapshot(uuid, integer, integer)
  from public, anon, authenticated;
grant execute on function public.get_smart_inventory_snapshot(uuid, integer, integer)
  to authenticated;

comment on function public.get_smart_inventory_snapshot(uuid, integer, integer) is
  'Paginated deterministic Smart Inventory facts. Reliable estimates use established eligible history; provisional estimates use limited eligible history or the first partial month and are labelled separately. Requires active owner/manager/employee membership and enabled Smart Insights.';
