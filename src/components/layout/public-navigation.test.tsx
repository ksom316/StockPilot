import { render, screen } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { useState } from "react"
import { MemoryRouter, Route, Routes } from "react-router-dom"
import { describe, expect, it } from "vitest"
import { AppShell } from "@/components/layout/app-shell"
import { HomePage } from "@/pages/home-page"
import { createAuthValue, createBusinessValue, testBusiness, testMembership, testSession, TestAuthProvider, TestBusinessProvider } from "@/test/auth-test-utils"

function NavigationHarness({ initialSession = null, isLoading = false }: { initialSession?: typeof testSession | null; isLoading?: boolean }) {
  const [session, setSession] = useState(initialSession)
  return <TestAuthProvider value={createAuthValue({ session, user: session?.user ?? null, isLoading, signOut: async () => setSession(null) })}>
    <TestBusinessProvider value={createBusinessValue({ business: session ? testBusiness : null, membership: session ? testMembership : null, role: session ? "owner" : null, enabledModules: [], onboardingRequired: false })}>
      <MemoryRouter initialEntries={["/"]}><Routes><Route element={<AppShell />} path="/"><Route element={<HomePage />} index /></Route><Route element={<AppShell />} path="/login"><Route element={<HomePage />} index /></Route></Routes></MemoryRouter>
    </TestBusinessProvider>
  </TestAuthProvider>
}

describe("authentication-aware landing navigation", () => {
  it("shows public navigation while signed out", () => { render(<NavigationHarness />); expect(screen.getAllByRole("link", { name: "Sign in" })[0]).toHaveAttribute("href", "/login"); expect(screen.getAllByRole("link", { name: "Get started" })[0]).toHaveAttribute("href", "/signup") })
  it("shows authenticated controls for an authenticated landing visit", () => { render(<NavigationHarness initialSession={testSession} />); expect(screen.getByRole("button", { name: /account menu/i })).toBeInTheDocument(); expect(screen.queryByRole("link", { name: "Sign in" })).not.toBeInTheDocument() })
  it("switches immediately to public navigation after sign-out", async () => { const user = userEvent.setup(); render(<NavigationHarness initialSession={testSession} />); await user.click(screen.getByRole("button", { name: /account menu/i })); await user.click(screen.getByRole("menuitem", { name: /sign out/i })); expect(await screen.findAllByRole("link", { name: "Sign in" })).toHaveLength(2); expect(screen.queryByRole("button", { name: /account menu/i })).not.toBeInTheDocument() })
  it("does not render public or authenticated navigation during session initialization", () => { render(<NavigationHarness isLoading />); expect(screen.getByRole("status")).toHaveTextContent(/restoring your session/i); expect(screen.queryByRole("link", { name: "Sign in" })).not.toBeInTheDocument(); expect(screen.queryByRole("button", { name: "Sign out" })).not.toBeInTheDocument() })
})
