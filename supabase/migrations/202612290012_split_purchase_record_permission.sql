alter table public.team_member_permission_overrides drop constraint team_member_permission_key_check;
alter table public.team_member_permission_overrides add constraint team_member_permission_key_check check (permission_key in (
  'products.view','products.manage','inventory.view','inventory.adjust',
  'sales.view','sales.record','customers.view','customers.create','customers.manage',
  'purchasing.view','purchasing.record','purchasing.manage','finance.view','finance.manage','analytics.view','team.manage'
));
alter table public.team_manager_delegatable_permissions drop constraint team_manager_delegatable_key_check;
alter table public.team_manager_delegatable_permissions add constraint team_manager_delegatable_key_check check (permission_key in (
  'products.view','products.manage','inventory.view','inventory.adjust',
  'sales.view','sales.record','customers.view','customers.create','customers.manage',
  'purchasing.view','purchasing.record','purchasing.manage','finance.view','finance.manage','analytics.view'
));

create or replace function private.default_business_permission(p_role public.business_role,p_key text)
returns boolean language sql immutable set search_path = '' as $$
select case p_key
  when 'products.view' then p_role in ('owner','manager','employee','cashier')
  when 'products.manage' then p_role in ('owner','manager','employee')
  when 'inventory.view' then p_role in ('owner','manager','employee','cashier')
  when 'inventory.adjust' then p_role in ('owner','manager','employee')
  when 'sales.view' then p_role in ('owner','manager','employee','cashier')
  when 'sales.record' then p_role in ('owner','manager','employee','cashier')
  when 'customers.view' then p_role in ('owner','manager')
  when 'customers.create' then p_role in ('owner','manager','employee','cashier')
  when 'customers.manage' then p_role in ('owner','manager')
  when 'purchasing.view' then p_role in ('owner','manager','employee')
  when 'purchasing.record' then p_role in ('owner','manager','employee')
  when 'purchasing.manage' then p_role in ('owner','manager')
  when 'finance.view' then p_role in ('owner','manager')
  when 'finance.manage' then p_role in ('owner','manager')
  when 'analytics.view' then p_role in ('owner','manager')
  when 'team.manage' then p_role in ('owner','manager')
  else false end;
$$;

do $$
declare v_sig regprocedure; v_def text; v_old text; v_new text;
begin
  v_sig := 'public.record_purchase(jsonb,uuid,uuid,text)'::regprocedure;
  v_def := pg_get_functiondef(v_sig);
  v_old := 'and private.has_business_permission(product.business_id, ''purchasing.manage'')';
  v_new := 'and private.has_business_permission(product.business_id, ''purchasing.record'')';
  if position(v_old in v_def)=0 then raise exception 'Could not safely locate purchase record permission guard'; end if;
  execute replace(v_def,v_old,v_new);

  v_sig := 'private.has_business_permission(uuid,text,uuid)'::regprocedure;
  v_def := pg_get_functiondef(v_sig);
  v_old := '''purchasing.view'',''purchasing.manage'',''finance.view''';
  v_new := '''purchasing.view'',''purchasing.record'',''purchasing.manage'',''finance.view''';
  if position(v_old in v_def)=0 then raise exception 'Could not safely locate effective permission validation'; end if;
  execute replace(v_def,v_old,v_new);

  v_sig := 'public.get_team_member_permissions(uuid,uuid)'::regprocedure;
  v_def := pg_get_functiondef(v_sig);
  v_old := '(11,''purchasing.manage'',''Manage suppliers and purchases''),(12,''finance.view'',''View finances'')';
  v_new := '(11,''purchasing.record'',''Record purchases''),(12,''purchasing.manage'',''Manage suppliers and purchasing settings''),(13,''finance.view'',''View finances'')';
  if position(v_old in v_def)=0 then raise exception 'Could not safely locate Team permission catalogue purchasing entry'; end if;
  v_def := replace(v_def,v_old,v_new);
  v_def := replace(v_def,'(13,''finance.manage'',''Manage expenses''),(14,''analytics.view'',''View analytics''),(15,''team.manage'',''Manage team'')',
    '(14,''finance.manage'',''Manage expenses''),(15,''analytics.view'',''View analytics''),(16,''team.manage'',''Manage team'')');
  execute v_def;

  v_sig := 'public.set_team_member_permissions(uuid,uuid,jsonb)'::regprocedure;
  v_def := pg_get_functiondef(v_sig);
  v_old := '''purchasing.view'',''purchasing.manage'',''finance.view''';
  v_new := '''purchasing.view'',''purchasing.record'',''purchasing.manage'',''finance.view''';
  if position(v_old in v_def)=0 then raise exception 'Could not safely locate Team member permission validation'; end if;
  execute replace(v_def,v_old,v_new);

  v_sig := 'public.set_manager_delegatable_permissions(uuid,text[])'::regprocedure;
  v_def := pg_get_functiondef(v_sig);
  v_old := '''purchasing.view'',''purchasing.manage'',''finance.view''';
  v_new := '''purchasing.view'',''purchasing.record'',''purchasing.manage'',''finance.view''';
  if position(v_old in v_def)=0 then raise exception 'Could not safely locate manager delegation validation'; end if;
  execute replace(v_def,v_old,v_new);
end;
$$;
