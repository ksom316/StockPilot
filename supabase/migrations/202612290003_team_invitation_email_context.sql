-- Allow authenticated team administrators to retrieve only the details needed
-- to send an existing pending invitation through the email provider.
create or replace function public.get_team_invitation_email_context(
  p_business_id uuid,
  p_invitation_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role public.business_role;
  v_invitation public.team_invitations%rowtype;
  v_business_name text;
  v_inviter_name text;
begin
  v_role := private.require_team_admin(p_business_id);

  select *
  into v_invitation
  from public.team_invitations
  where id = p_invitation_id
    and business_id = p_business_id
  for share;

  if not found or v_invitation.status <> 'pending' or v_invitation.expires_at <= now() then
    raise exception 'Pending invitation is unavailable' using errcode = '42501';
  end if;

  if v_role = 'manager' and v_invitation.role not in ('employee', 'cashier') then
    raise exception 'Managers cannot send this invitation' using errcode = '42501';
  end if;

  select name into v_business_name
  from public.businesses
  where id = p_business_id;

  select coalesce(nullif(btrim(display_name), ''), 'Your business administrator')
  into v_inviter_name
  from public.profiles
  where id = v_invitation.invited_by;

  return jsonb_build_object(
    'email', v_invitation.email,
    'role', v_invitation.role,
    'businessName', v_business_name,
    'inviterName', coalesce(v_inviter_name, 'Your business administrator'),
    'expiresAt', v_invitation.expires_at
  );
end;
$$;

revoke all on function public.get_team_invitation_email_context(uuid, uuid) from public, anon;
grant execute on function public.get_team_invitation_email_context(uuid, uuid) to authenticated;

comment on function public.get_team_invitation_email_context(uuid, uuid) is
  'Returns minimal pending invitation email details to an authorized team administrator; does not expose invitation acceptance credentials.';
