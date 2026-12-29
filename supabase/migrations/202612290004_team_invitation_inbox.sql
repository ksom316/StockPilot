-- Invitation inbox for authenticated, verified invitees.
alter type public.team_invitation_status add value if not exists 'declined';

create function public.get_my_team_invitations()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_email text;
  v_invitations jsonb;
begin
  if v_user_id is null then
    raise exception 'Authentication is required' using errcode = '42501';
  end if;

  select lower(email) into v_email
  from auth.users
  where id = v_user_id and email_confirmed_at is not null;

  if v_email is null then
    raise exception 'A verified account email is required' using errcode = '42501';
  end if;

  update public.team_invitations
  set status = 'expired'
  where email = v_email and status = 'pending' and expires_at <= now();

  select coalesce(jsonb_agg(jsonb_build_object(
    'invitationId', invitation.id,
    'businessId', invitation.business_id,
    'businessName', business.name,
    'role', invitation.role,
    'invitedByName', profile.display_name,
    'createdAt', invitation.created_at,
    'expiresAt', invitation.expires_at
  ) order by invitation.created_at, invitation.id), '[]'::jsonb)
  into v_invitations
  from public.team_invitations invitation
  join public.businesses business on business.id = invitation.business_id
  join public.profiles profile on profile.id = invitation.invited_by
  join public.business_modules module
    on module.business_id = invitation.business_id
   and module.module = 'team'
   and module.enabled
  where invitation.email = v_email
    and invitation.status = 'pending'
    and invitation.expires_at > now();

  return v_invitations;
end;
$$;

create function public.decline_team_invitation(p_invitation_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_email text;
  v_invitation public.team_invitations%rowtype;
begin
  if v_user_id is null then
    raise exception 'Authentication is required' using errcode = '42501';
  end if;

  select lower(email) into v_email
  from auth.users
  where id = v_user_id and email_confirmed_at is not null;

  if v_email is null then
    raise exception 'A verified account email is required' using errcode = '42501';
  end if;

  select * into v_invitation
  from public.team_invitations
  where id = p_invitation_id
  for update;

  if not found or v_invitation.email <> v_email
     or v_invitation.status <> 'pending'
     or v_invitation.expires_at <= now() then
    raise exception 'Invitation is unavailable' using errcode = '42501';
  end if;

  update public.team_invitations
  set status = 'declined'
  where id = v_invitation.id;

  return jsonb_build_object('invitationId', v_invitation.id, 'status', 'declined');
end;
$$;

revoke all on function public.get_my_team_invitations() from public, anon;
revoke all on function public.decline_team_invitation(uuid) from public, anon;
grant execute on function public.get_my_team_invitations() to authenticated;
grant execute on function public.decline_team_invitation(uuid) to authenticated;

comment on function public.get_my_team_invitations() is
  'Lists pending invitations matching the authenticated user verified email without exposing other invitees.';
comment on function public.decline_team_invitation(uuid) is
  'Declines a pending invitation only when its email matches the authenticated user verified email.';
