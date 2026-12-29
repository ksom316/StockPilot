begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

insert into auth.users (id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
values
  ('00000000-0000-0000-0000-000000003301','authenticated','authenticated','module-owner@basis.test','',now(),'{}','{}',now(),now()),
  ('00000000-0000-0000-0000-000000003302','authenticated','authenticated','module-manager@basis.test','',now(),'{}','{}',now(),now()),
  ('00000000-0000-0000-0000-000000003303','authenticated','authenticated','module-employee@basis.test','',now(),'{}','{}',now(),now());

insert into public.businesses (id,name,currency,timezone,owner_user_id)
values ('10000000-0000-0000-0000-000000003301','Module Gate Test Business','USD','UTC','00000000-0000-0000-0000-000000003301');

insert into public.business_members (business_id,user_id,role,status)
values
  ('10000000-0000-0000-0000-000000003301','00000000-0000-0000-0000-000000003302','manager','active'),
  ('10000000-0000-0000-0000-000000003301','00000000-0000-0000-0000-000000003303','employee','active');

-- Explicit grants must never override a disabled optional module.
insert into public.team_member_permission_overrides (business_id,user_id,permission_key,allowed,updated_by)
values
  ('10000000-0000-0000-0000-000000003301','00000000-0000-0000-0000-000000003302','sales.view',true,'00000000-0000-0000-0000-000000003301'),
  ('10000000-0000-0000-0000-000000003301','00000000-0000-0000-0000-000000003302','customers.view',true,'00000000-0000-0000-0000-000000003301'),
  ('10000000-0000-0000-0000-000000003301','00000000-0000-0000-0000-000000003302','purchasing.record',true,'00000000-0000-0000-0000-000000003301'),
  ('10000000-0000-0000-0000-000000003301','00000000-0000-0000-0000-000000003302','finance.view',true,'00000000-0000-0000-0000-000000003301'),
  ('10000000-0000-0000-0000-000000003301','00000000-0000-0000-0000-000000003302','analytics.view',true,'00000000-0000-0000-0000-000000003301'),
  ('10000000-0000-0000-0000-000000003301','00000000-0000-0000-0000-000000003302','ai_analyst.view',true,'00000000-0000-0000-0000-000000003301'),
  ('10000000-0000-0000-0000-000000003301','00000000-0000-0000-0000-000000003302','team.manage',true,'00000000-0000-0000-0000-000000003301'),
  ('10000000-0000-0000-0000-000000003301','00000000-0000-0000-0000-000000003303','customers.view',true,'00000000-0000-0000-0000-000000003301');

set local role authenticated;
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-000000003301","role":"authenticated"}',true);

select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','sales.view'),false,'owner cannot use Sales while the module is disabled');
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','customers.view'),false,'owner cannot use Customers while the module is disabled');
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','purchasing.record'),false,'owner cannot use Purchasing while the module is disabled');
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','finance.view'),false,'owner cannot use Finance while the module is disabled');
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','analytics.view'),false,'owner cannot use Analytics while the module is disabled');
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','ai_analyst.view'),false,'owner cannot use AI Analyst while the module is disabled');
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','team.manage'),false,'owner cannot use Team while the module is disabled');

-- Core inventory and product permissions remain available without optional modules.
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','products.view'),true,'owner retains core product access');
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','inventory.adjust'),true,'owner retains core inventory access');

select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-000000003302","role":"authenticated"}',true);
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','sales.view'),false,'manager override cannot enable disabled Sales');
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','customers.view'),false,'manager override cannot enable disabled Customers');
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','purchasing.record'),false,'manager override cannot enable disabled Purchasing');
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','finance.view'),false,'manager override cannot enable disabled Finance');
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','analytics.view'),false,'manager override cannot enable disabled Analytics');
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','ai_analyst.view'),false,'manager override cannot enable disabled AI Analyst');
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','team.manage'),false,'manager override cannot enable disabled Team');
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','inventory.view'),true,'manager retains core inventory access');

select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-000000003303","role":"authenticated"}',true);
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','customers.view'),false,'employee override cannot enable disabled Customers');

reset role;
update public.business_modules
set enabled=true
where business_id='10000000-0000-0000-0000-000000003301'
  and module in ('sales','customers','purchasing','expenses','analytics','ai_analyst','team');

set local role authenticated;
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-000000003301","role":"authenticated"}',true);
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','customers.view'),true,'owner has access when Customers is enabled');
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','sales.view'),true,'owner has access when Sales is enabled');
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','purchasing.record'),true,'owner has access when Purchasing is enabled');
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','finance.view'),true,'owner has access when Finance is enabled');
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','analytics.view'),true,'owner has access when Analytics is enabled');
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','ai_analyst.view'),true,'owner has access when AI Analyst is enabled');
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','team.manage'),true,'owner has access when Team is enabled');

select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-000000003302","role":"authenticated"}',true);
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','sales.view'),true,'manager override works when Sales is enabled');
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','customers.view'),true,'manager override works when Customers is enabled');
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','purchasing.record'),true,'manager override works when Purchasing is enabled');
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','finance.view'),true,'manager override works when Finance is enabled');
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','analytics.view'),true,'manager override works when Analytics is enabled');
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','ai_analyst.view'),true,'manager override works when AI Analyst is enabled');
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','team.manage'),true,'manager override works when Team is enabled');

select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-000000003303","role":"authenticated"}',true);
select is(private.has_business_permission('10000000-0000-0000-0000-000000003301','customers.view'),true,'employee override works when Customers is enabled');

select * from finish();
rollback;
