begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

insert into auth.users (id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
values
  ('00000000-0000-0000-0000-000000003401','authenticated','authenticated','role-owner@basis.test','',now(),'{}','{}',now(),now()),
  ('00000000-0000-0000-0000-000000003402','authenticated','authenticated','role-manager@basis.test','',now(),'{}','{}',now(),now()),
  ('00000000-0000-0000-0000-000000003403','authenticated','authenticated','role-employee@basis.test','',now(),'{}','{}',now(),now());

insert into public.businesses (id,name,currency,timezone,owner_user_id)
values ('10000000-0000-0000-0000-000000003401','Role Permission Test Business','USD','UTC','00000000-0000-0000-0000-000000003401');

insert into public.business_members (business_id,user_id,role,status)
values
  ('10000000-0000-0000-0000-000000003401','00000000-0000-0000-0000-000000003402','manager','active'),
  ('10000000-0000-0000-0000-000000003401','00000000-0000-0000-0000-000000003403','employee','active');

update public.business_modules set enabled=true
where business_id='10000000-0000-0000-0000-000000003401'
  and module in ('team','expenses');

set local role authenticated;
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-000000003401","role":"authenticated"}',true);

select lives_ok(
  $$ select public.set_team_role_permissions(
    '10000000-0000-0000-0000-000000003401',
    'manager',
    '{"finance.manage":false,"inventory.adjust":false}'::jsonb
  ) $$,
  'owner can customise Manager role defaults'
);
select is(
  private.has_business_permission('10000000-0000-0000-0000-000000003401','finance.manage','00000000-0000-0000-0000-000000003402'),
  false,
  'manager receives the owner-configured role default'
);

select lives_ok(
  $$ select public.set_team_member_permissions(
    '10000000-0000-0000-0000-000000003401',
    '00000000-0000-0000-0000-000000003402',
    '{"finance.manage":true}'::jsonb
  ) $$,
  'owner can grant an individual permission to a Manager'
);
select is(
  private.has_business_permission('10000000-0000-0000-0000-000000003401','finance.manage','00000000-0000-0000-0000-000000003402'),
  true,
  'individual Manager override takes priority over role default'
);

select lives_ok(
  $$ select public.set_team_member_permissions(
    '10000000-0000-0000-0000-000000003401',
    '00000000-0000-0000-0000-000000003403',
    '{"finance.view":true}'::jsonb
  ) $$,
  'owner can grant a permission to an Employee outside its role defaults'
);
select is(
  private.has_business_permission('10000000-0000-0000-0000-000000003401','finance.view','00000000-0000-0000-0000-000000003403'),
  true,
  'Employee individual grant works'
);

select lives_ok(
  $$ select public.change_team_member_role(
    '10000000-0000-0000-0000-000000003401',
    (select id from public.business_members where business_id='10000000-0000-0000-0000-000000003401' and user_id='00000000-0000-0000-0000-000000003403'),
    'cashier'
  ) $$,
  'owner can change the Employee role to Cashier'
);
select is(
  private.has_business_permission('10000000-0000-0000-0000-000000003401','finance.view','00000000-0000-0000-0000-000000003403'),
  true,
  'individual grant survives a role change'
);

select lives_ok(
  $$ insert into public.account_preferences(user_id,workspace_hint_dismissed)
     values ('00000000-0000-0000-0000-000000003401',true)
     on conflict(user_id) do update set workspace_hint_dismissed=excluded.workspace_hint_dismissed $$,
  'user can save workspace hint preference to their account'
);
select is(
  (select workspace_hint_dismissed from public.account_preferences where user_id='00000000-0000-0000-0000-000000003401'),
  true,
  'workspace hint preference is saved'
);

select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-000000003402","role":"authenticated"}',true);
select throws_ok(
  $$ select public.set_team_role_permissions('10000000-0000-0000-0000-000000003401','employee','{"finance.view":true}'::jsonb) $$,
  '42501',
  'Only the owner can manage role permissions',
  'Manager cannot change role defaults'
);
select is(
  (select count(*)::integer from public.account_preferences where user_id='00000000-0000-0000-0000-000000003401'),
  0,
  'another member cannot read the owner account preference'
);

select * from finish();
rollback;
