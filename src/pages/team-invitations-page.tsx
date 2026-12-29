import { useEffect, useRef, useState } from "react"
import { useNavigate } from "react-router-dom"

import { Button } from "@/components/ui/button"
import { useAuth } from "@/features/auth/auth-context"
import { useBusiness } from "@/features/business/business-context"
import { useInvitationInboxMutations, useMyTeamInvitations } from "@/features/team/team-queries"
import { TeamDataError } from "@/features/team/team-types"

export function TeamInvitationsPage() {
  const navigate = useNavigate()
  const { signOut } = useAuth()
  const { refresh, switchBusiness } = useBusiness()
  const invitations = useMyTeamInvitations()
  const mutations = useInvitationInboxMutations()
  const [acceptedBusinessIds, setAcceptedBusinessIds] = useState<string[]>([])
  const [error, setError] = useState("")
  const finishingRef = useRef(false)

  useEffect(() => {
    if (invitations.isLoading || invitations.isError || invitations.data?.length || !acceptedBusinessIds.length || finishingRef.current) return
    finishingRef.current = true
    void (async () => {
      try {
        await refresh()
        await switchBusiness(acceptedBusinessIds[0])
        navigate("/dashboard", { replace: true })
      } catch {
        setError("Your invitations were accepted, but we couldn't open the workspace. Refresh and try again.")
        finishingRef.current = false
      }
    })()
  }, [acceptedBusinessIds, invitations.data, invitations.isError, invitations.isLoading, navigate, refresh, switchBusiness])

  const accept = async (invitationId: string, businessId: string) => {
    setError("")
    try {
      await mutations.accept.mutateAsync(invitationId)
      setAcceptedBusinessIds((current) => [...current, businessId])
    } catch (cause) {
      setError(cause instanceof TeamDataError ? cause.message : "We couldn't accept this invitation.")
    }
  }

  const decline = async (invitationId: string) => {
    setError("")
    try {
      await mutations.decline.mutateAsync(invitationId)
    } catch (cause) {
      setError(cause instanceof TeamDataError ? cause.message : "We couldn't decline this invitation.")
    }
  }

  const busy = mutations.accept.isPending || mutations.decline.isPending || finishingRef.current

  return (
    <section aria-labelledby="team-invitations-heading" className="mx-auto max-w-3xl space-y-6">
      <header>
        <p className="text-sm font-medium text-primary">Your invitations</p>
        <h1 className="mt-1 text-3xl font-semibold tracking-tight" id="team-invitations-heading">Review your workspace invitations</h1>
        <p className="mt-2 text-muted-foreground">Accept or decline each invitation before setting up a business of your own. You can join more than one business.</p>
      </header>

      {invitations.isLoading && <p className="text-sm text-muted-foreground" role="status">Checking your invitations…</p>}
      {invitations.isError && <div className="rounded-lg border border-destructive/25 p-4 text-sm text-destructive" role="alert">We couldn't load your invitations. <Button className="ml-2" onClick={() => void invitations.refetch()} size="sm" variant="outline">Try again</Button></div>}

      {invitations.data?.map((invitation) => (
        <article className="rounded-xl border border-border bg-card p-5" key={invitation.invitationId}>
          <div className="flex flex-col gap-3 sm:flex-row sm:items-start sm:justify-between">
            <div>
              <h2 className="text-lg font-semibold">{invitation.businessName}</h2>
              <p className="mt-1 text-sm text-muted-foreground">Invited by {invitation.invitedByName}</p>
              <p className="mt-1 text-sm">Role offered: <span className="font-medium capitalize">{invitation.role}</span></p>
              <p className="mt-1 text-xs text-muted-foreground">Expires {new Date(invitation.expiresAt).toLocaleDateString()}</p>
            </div>
            <div className="flex gap-2">
              <Button disabled={busy} onClick={() => void accept(invitation.invitationId, invitation.businessId)}>Accept</Button>
              <Button disabled={busy} onClick={() => void decline(invitation.invitationId)} variant="outline">Decline</Button>
            </div>
          </div>
        </article>
      ))}

      {error && <p className="rounded-lg border border-destructive/25 bg-destructive/5 p-3 text-sm text-destructive" role="alert">{error}</p>}

      {!invitations.isLoading && !invitations.isError && invitations.data?.length === 0 && acceptedBusinessIds.length === 0 && (
        <div className="rounded-xl border border-border bg-card p-6">
          <h2 className="text-lg font-semibold">No invitations left</h2>
          <p className="mt-2 text-sm text-muted-foreground">You declined all pending invitations. You can now create your own business or sign out.</p>
          <div className="mt-5 flex flex-wrap gap-2">
            <Button onClick={() => navigate("/onboarding", { replace: true })}>Create my business</Button>
            <Button onClick={() => void signOut()} variant="outline">Sign out</Button>
          </div>
          <p className="mt-4 text-xs text-muted-foreground">Account deletion is not available here yet. It needs a separate secure process to protect business data and other members.</p>
        </div>
      )}

      {acceptedBusinessIds.length > 0 && invitations.data?.length ? (
        <p className="text-sm text-muted-foreground">Your accepted invitations are saved. Please review the remaining invitations before continuing.</p>
      ) : null}
    </section>
  )
}
