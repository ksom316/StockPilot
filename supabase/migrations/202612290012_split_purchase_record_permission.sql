-- Separate recording a purchase from managing supplier and purchasing settings.
alter table public.team_member_permission_overrides drop constraint team_member_permission_key_check;
alter table public.team_member_permission_overrides add constraint team_member_permission_key_check check (permission_key in (
  'products.view','products.manage','inventory.view','inventory.adjust',
  'sales.view','sales.record','customers.view','customers.create','customers.manage',
  'purchasing.view','purchasing.record','purchasing.manage','finance.view','finance.manage','analytics.view','ai_analyst.view','team.manage'
));
alter table public.team_manager_delegatable_permissions drop constraint team_manager_delegatable_key_check;
alter table public.team_manager_delegatable_permissions add constraint team_manager_delegatable_key_check check (permission_key in (
  'products.view','products.manage','inventory.view','inventory.adjust',
  'sales.view','sales.record','customers.view','customers.create','customers.manage',
  'purchasing.view','purchasing.record','purchasing.manage','finance.view','finance.manage','analytics.view','ai_analyst.view'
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
  when 'ai_analyst.view' then p_role in ('owner','manager')
  when 'team.manage' then p_role in ('owner','manager')
  else false end;
$$;

do $$
declare v_sig regprocedure; v_def text;
begin
  v_sig := 'private.has_business_permission(uuid,text,uuid)'::regprocedure;
  v_def := pg_get_functiondef(v_sig);
  if position('purchasing.record' in v_def)=0 then
    v_def := replace(v_def, '''purchasing.view'',''purchasing.manage''', '''purchasing.view'',''purchasing.record'',''purchasing.manage''');
  end if;
  if position('purchasing.record' in v_def)=0 then raise exception 'Could not safely extend effective permission validation'; end if;
  execute v_def;

  v_sig := 'public.get_team_member_permissions(uuid,uuid)'::regprocedure;
  v_def := pg_get_functiondef(v_sig);
  if position('purchasing.record' in v_def)=0 then
    v_def := regexp_replace(v_def,
      '(11,\s*''purchasing.manage''\s*,\s*''Manage suppliers and purchases'')',
      '(11,''purchasing.record'',''Record purchases''),(12,''purchasing.manage'',''Manage suppliers and purchasing settings'')');
    v_def := regexp_replace(v_def, '\(12,\s*''finance.view''', '(13,''finance.view''');
    v_def := regexp_replace(v_def, '\(13,\s*''finance.manage''', '(14,''finance.manage''');
    v_def := regexp_replace(v_def, '\(14,\s*''analytics.view''', '(15,''analytics.view''');
    v_def := regexp_replace(v_def, '\(15,\s*''team.manage''', '(16,''team.manage''');
  end if;
  if position('purchasing.record' in v_def)=0 then raise exception 'Could not safely extend Team permission catalogue'; end if;
  execute v_def;

  v_sig := 'public.set_team_member_permissions(uuid,uuid,jsonb)'::regprocedure;
  v_def := pg_get_functiondef(v_sig);
  if position('purchasing.record' in v_def)=0 then
    v_def := replace(v_def, '''purchasing.view'',''purchasing.manage''', '''purchasing.view'',''purchasing.record'',''purchasing.manage''');
  end if;
  if position('ai_analyst.view' in v_def)=0 then v_def := replace(v_def, '''analytics.view''', '''analytics.view'',''ai_analyst.view'''); end if;
  if position('purchasing.record' in v_def)=0 or position('ai_analyst.view' in v_def)=0 then raise exception 'Could not safely extend member permission validation'; end if;
  execute v_def;

  v_sig := 'public.set_manager_delegatable_permissions(uuid,text[])'::regprocedure;
  v_def := pg_get_functiondef(v_sig);
  if position('purchasing.record' in v_def)=0 then
    v_def := replace(v_def, '''purchasing.view'',''purchasing.manage''', '''purchasing.view'',''purchasing.record'',''purchasing.manage''');
  end if;
  if position('ai_analyst.view' in v_def)=0 then
    v_def := regexp_replace(v_def, '''finance.view'',''finance.manage''', '''finance.view'',''finance.manage'',''analytics.view'',''ai_analyst.view''');
  end if;
  if position('purchasing.record' in v_def)=0 or position('ai_analyst.view' in v_def)=0 then raise exception 'Could not safely extend manager delegation validation'; end if;
  execute v_def;

  v_sig := 'public.record_purchase(jsonb,uuid,uuid,text)'::regprocedure;
  v_def := pg_get_functiondef(v_sig);
  if position('purchasing.record' in v_def)=0 then
    v_def := replace(v_def, 'and private.has_business_permission(product.business_id, ''purchasing.manage'')',
      'and private.has_business_permission(product.business_id, ''purchasing.record'')');
  end if;
  if position('purchasing.record' in v_def)=0 then raise exception 'Could not safely switch purchase receipt permission'; end if;
  execute v_def;
end;
$$;
