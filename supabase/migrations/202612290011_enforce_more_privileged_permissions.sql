-- Extend permission enforcement to analytics, purchasing, manual stock changes and expenses.
create or replace function private.has_finance_access(p_business_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select private.has_business_permission(p_business_id,'finance.view')
    and exists(select 1 from public.business_modules module
      where module.business_id=p_business_id and module.module='expenses' and module.enabled);
$$;

do $$
declare v_sig regprocedure; v_def text; v_old text; v_new text;
begin
  -- Analytics workspace and dashboard overview.
  v_sig := 'public.get_analytics_workspace(uuid,date,date)'::regprocedure;
  v_def := pg_get_functiondef(v_sig);
  v_old := '  if not v_analytics_enabled then' || chr(10) || '    raise exception ''Analytics is not enabled for this business'' using errcode = ''42501'';' || chr(10) || '  end if;';
  v_new := v_old || chr(10) || '  if not private.has_business_permission(p_business_id, ''analytics.view'') then raise exception ''Analytics access is required'' using errcode = ''42501''; end if;';
  if position(v_old in v_def)=0 then raise exception 'Could not safely locate analytics workspace module guard'; end if;
  execute replace(v_def,v_old,v_new);

  v_sig := 'public.get_business_overview(uuid,date,date)'::regprocedure;
  v_def := pg_get_functiondef(v_sig);
  v_old := '  if v_role is null then' || chr(10) || '    raise exception ''Business is unavailable'' using errcode = ''42501'';' || chr(10) || '  end if;';
  v_new := v_old || chr(10) || '  if not private.has_business_permission(p_business_id, ''analytics.view'') then raise exception ''Analytics access is required'' using errcode = ''42501''; end if;';
  if position(v_old in v_def)=0 then raise exception 'Could not safely locate business overview membership guard'; end if;
  execute replace(v_def,v_old,v_new);

  -- Customer activity is a read permission, separate from customer creation.
  v_sig := 'public.get_customer_activity(uuid,uuid)'::regprocedure;
  v_def := pg_get_functiondef(v_sig);
  v_old := 'or v_role is null or v_role not in (''owner'', ''manager'') then';
  v_new := 'or not private.has_business_permission(p_business_id, ''customers.view'') then';
  if position(v_old in v_def)=0 then raise exception 'Could not safely locate customer activity permission guard'; end if;
  execute replace(v_def,v_old,v_new);

  -- Report type selects the permission required for each report.
  v_sig := 'public.get_report(uuid,text,date,date,integer,integer)'::regprocedure;
  v_def := pg_get_functiondef(v_sig);
  v_old := '  if v_role is null then raise exception ''Business is unavailable'' using errcode = ''42501''; end if;';
  v_new := v_old || chr(10) || '  if not case p_report_type when ''inventory'' then private.has_business_permission(p_business_id, ''inventory.view'') when ''inventory_movements'' then private.has_business_permission(p_business_id, ''inventory.view'') when ''sales'' then private.has_business_permission(p_business_id, ''sales.view'') when ''purchasing'' then private.has_business_permission(p_business_id, ''purchasing.view'') when ''expenses'' then private.has_business_permission(p_business_id, ''finance.view'') else false end then raise exception ''This report is not available for your permissions'' using errcode = ''42501''; end if;';
  if position(v_old in v_def)=0 then raise exception 'Could not safely locate report membership guard'; end if;
  execute replace(v_def,v_old,v_new);

  -- Manual stock movements and purchase receipts are privileged RPCs.
  v_sig := 'public.record_inventory_movement(uuid,public.inventory_movement_type,numeric,text,public.inventory_source_type,uuid)'::regprocedure;
  v_def := pg_get_functiondef(v_sig);
  v_old := 'and private.active_business_role(product.business_id) in (''owner'', ''manager'', ''employee'')';
  v_new := 'and private.has_business_permission(product.business_id, ''inventory.adjust'')';
  if position(v_old in v_def)=0 then raise exception 'Could not safely locate manual inventory permission guard'; end if;
  execute replace(v_def,v_old,v_new);

  v_sig := 'public.record_purchase(jsonb,uuid,uuid,text)'::regprocedure;
  v_def := pg_get_functiondef(v_sig);
  v_old := 'and private.active_business_role(product.business_id) in (''owner'', ''manager'', ''employee'')';
  v_new := 'and private.has_business_permission(product.business_id, ''purchasing.manage'')';
  if position(v_old in v_def)=0 then raise exception 'Could not safely locate purchase permission guard'; end if;
  execute replace(v_def,v_old,v_new);

  -- Expense writes require manage, while finance reads use finance.view.
  v_sig := 'public.create_expense(uuid,uuid,numeric,date,text,text)'::regprocedure;
  v_def := pg_get_functiondef(v_sig);
  v_old := 'or not private.has_finance_access(p_business_id) then';
  v_new := 'or not private.has_business_permission(p_business_id, ''finance.manage'') then';
  if position(v_old in v_def)=0 then raise exception 'Could not safely locate create expense permission guard'; end if;
  execute replace(v_def,v_old,v_new);

  v_sig := 'public.update_expense(uuid,uuid,numeric,date,text,text)'::regprocedure;
  v_def := pg_get_functiondef(v_sig);
  v_old := 'or not private.has_finance_access(v_before.business_id) then';
  v_new := 'or not private.has_business_permission(v_before.business_id, ''finance.manage'') then';
  if position(v_old in v_def)=0 then raise exception 'Could not safely locate update expense permission guard'; end if;
  execute replace(v_def,v_old,v_new);

  v_sig := 'public.void_expense(uuid,text)'::regprocedure;
  v_def := pg_get_functiondef(v_sig);
  v_old := 'or not private.has_finance_access(v_before.business_id) then';
  v_new := 'or not private.has_business_permission(v_before.business_id, ''finance.manage'') then';
  if position(v_old in v_def)=0 then raise exception 'Could not safely locate void expense permission guard'; end if;
  execute replace(v_def,v_old,v_new);
end;
$$;
