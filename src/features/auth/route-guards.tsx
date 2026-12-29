import { Navigate, Outlet, useLocation } from "react-router-dom"

import { useAuth } from "@/features/auth/auth-context"
import { useBusiness } from "@/features/business/business-context"
import type { OptionalModule } from "@/features/business/modules"
import { useMyTeamInvitations } from "@/features/team/team-queries"

export function RouteLoadingScreen({ message = "Loading your workspace…" }: { message?: string }) {
  return (
    <div className="flex min-h-[50vh] items-center justify-center" role="status">
      <div className="flex items-center gap-3 text-sm text-muted-foreground">
        <span aria-hidden="true" className="size-5 animate-spin rounded-full border-2 border-border border-t-primary" />
        {message}
      </div>
    </div>
  )
}

export function RequireAuth() {
  const { session, isLoading, initializationError, retryInitialization } = useAuth()
  const location = useLocation()

  if (isLoading) return <RouteLoadingScreen message="Restoring your session…" />
  if (initializationError) return <AuthInitializationError message={initializationError} onRetry={retryInitialization} />
  if (!session) {
    const requestedPath = `${location.pathname}${location.search}${location.hash}`
    const destination = location.pathname === "/team/accept" ? "/signup" : "/login"
    const signupRedirect = location.pathname === "/team/accept"
      ? `?redirectTo=${encodeURIComponent(requestedPath)}`
      : ""
    return <Navigate replace state={{ from: location }} to={`${destination}${signupRedirect}`} />
  }

  return <Outlet />
}

export function PublicOnly() {
  const { session, isLoading, initializationError, retryInitialization } = useAuth()
  const location = useLocation()

  if (isLoading) return <RouteLoadingScreen message="Restoring your session…" />
  if (initializationError) return <AuthInitializationError message={initializationError} onRetry={retryInitialization} />
  if (session) {
    const destination = (location.state as { from?: { pathname?: string; search?: string; hash?: string } } | null)?.from
    const redirectTo = new URLSearchParams(location.search).get("redirectTo")
    const safeRedirect = redirectTo?.startsWith("/") && !redirectTo.startsWith("//") && !redirectTo.includes("\\")
      ? redirectTo
      : null
    const to = safeRedirect ?? (destination?.pathname ? `${destination.pathname}${destination.search ?? ""}${destination.hash ?? ""}` : "/dashboard")
    return <Navigate replace to={to} />
  }

  return <Outlet />
}

function AuthInitializationError({ message, onRetry }: { message: string; onRetry: () => void }) {
  return (
    <section className="mx-auto max-w-lg rounded-xl border border-destructive/25 bg-card p-6 text-center shadow-sm" role="alert">
      <h1 className="text-xl font-semibold">Session unavailable</h1>
      <p className="mt-2 text-muted-foreground">{message}</p>
      <button className="mt-5 rounded-md bg-primary px-4 py-2 text-sm font-medium text-primary-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-primary/30" onClick={onRetry} type="button">
        Try again
      </button>
    </section>
  )
}

function WorkspaceError() {
  const { error, refresh } = useBusiness()
  if (!error) return null

  return (
    <section className="mx-auto max-w-lg rounded-xl border border-destructive/25 bg-card p-6 text-center shadow-sm">
      <h1 className="text-xl font-semibold">Workspace unavailable</h1>
      <p className="mt-2 text-muted-foreground">{error}</p>
      <button className="mt-5 rounded-md bg-primary px-4 py-2 text-sm font-medium text-primary-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-primary/30" onClick={() => void refresh()} type="button">
        Try again
      </button>
    </section>
  )
}

export function RequireBusiness() {
  const { business, isLoading, error } = useBusiness()

  if (isLoading) return <RouteLoadingScreen />
  if (error) return <WorkspaceError />
  if (!business) return <Navigate replace to="/onboarding" />

  return <Outlet />
}

export function RequireModule({ module, allowedRoles, allowDisabled = false }: { module: OptionalModule; allowedRoles?: Array<"owner" | "manager" | "employee" | "cashier">; allowDisabled?: boolean }) {
  const { enabledModules, isLoading, role } = useBusiness()

  if (isLoading) return <RouteLoadingScreen message="Checking available modules…" />
  if (!allowDisabled && !enabledModules.includes(module)) return <Navigate replace to="/dashboard" />
  if (allowedRoles && (!role || !allowedRoles.includes(role))) return <Navigate replace to="/dashboard" />

  return <Outlet />
}

export function RequireFinance() {
  return <RequireModule module="expenses" allowedRoles={["owner", "manager"]} />
}

export function OnboardingOnly() {
  const { business, isLoading, error } = useBusiness()
  const invitations = useMyTeamInvitations(!isLoading && !error && !business)

  if (isLoading) return <RouteLoadingScreen />
  if (error) return <WorkspaceError />
  if (business) return <Navigate replace to="/dashboard" />
  if (invitations.isLoading) return <RouteLoadingScreen message="Checking your invitations…" />
  if (invitations.isError) return <section className="mx-auto max-w-lg rounded-xl border border-destructive/25 bg-card p-6" role="alert"><h1 className="text-lg font-semibold">Invitations unavailable</h1><p className="mt-2 text-sm text-muted-foreground">We couldn't check whether someone invited you. Try again before creating a business.</p><button className="mt-4 rounded-md bg-primary px-4 py-2 text-sm font-medium text-primary-foreground" onClick={() => void invitations.refetch()} type="button">Try again</button></section>
  if (invitations.data?.length) return <Navigate replace to="/team/invitations" />

  return <Outlet />
}
