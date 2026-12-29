# Basis team invitation email setup

This feature sends an EmailJS message after a team invitation is created. The sender function checks the signed-in administrator and reads the invitation details through a permission-checked database function. The email link only pre-fills the invitation ID; accepting still requires a signed-in account with the matching verified email.

## EmailJS template

Configure the template with these variables:

- **To Email:** `{{to_email}}`
- **Subject:** `You're invited to join {{business_name}} on Basis`
- **From Name:** `Basis`
- **From Email:** use the EmailJS service default
- **Reply To:** your support email address

Template body:

```text
Hello,

{{inviter_name}} has invited you to join {{business_name}} on Basis as a {{invited_role}}.

Basis helps businesses manage their daily operations, inventory and sales.

Open this link to accept your invitation:
{{invitation_url}}

This invitation expires on {{expires_at}}.

If you weren't expecting this invitation, you can ignore this email.

Thanks,
The Basis Team
```

## Supabase setup

After merging the pull request:

1. Apply migration `202612290003_team_invitation_email_context.sql` to the Basis Supabase project.
2. Set these Edge Function secrets. Use the values from your EmailJS account and the exact production Basis URL:

```sh
npx supabase secrets set \
  EMAILJS_SERVICE_ID=service_fmay9jr \
  EMAILJS_TEMPLATE_ID=template_2bt362h \
  EMAILJS_PUBLIC_KEY=your_emailjs_public_key \
  SITE_URL=https://your-production-basis-domain \
  EMAIL_ALLOWED_ORIGINS=https://your-production-basis-domain \
  --project-ref gjbnsponctwoknlvfawx
```

Replace the template ID, public key, and domain placeholders before running the command. Add any other trusted frontend origins to `EMAIL_ALLOWED_ORIGINS`, separated by commas.

3. Deploy the Edge Function:

```sh
npx supabase functions deploy send-team-invitation --project-ref gjbnsponctwoknlvfawx
```

The EmailJS public key is kept in server-side function configuration here; no EmailJS credentials are embedded in the browser bundle.

## Behavior

- A newly created invitation is saved even if the email provider is temporarily unavailable.
- The Team page reports when delivery fails and offers **Resend email** for pending invitations.
- The server re-checks the caller's Team administrator permission and the invitation's pending status before each send.
- The invitation ID is not a bearer credential. The existing verified-email check remains the authority for acceptance.
