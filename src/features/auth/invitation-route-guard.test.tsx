import { render, screen } from "@testing-library/react"
import { MemoryRouter, Route, Routes, useLocation } from "react-router-dom"
import { describe, expect, it } from "vitest"

import { RequireAuth } from "@/features/auth/route-guards"
import { createAuthValue, TestAuthProvider } from "@/test/auth-test-utils"

function SignupDestination() {
  const location = useLocation()
  const from = location.state?.from as { pathname: string; search: string } | undefined

  return (
    <div>
      <h1>Create your account</h1>
      <p data-testid="invitation-destination">{`${from?.pathname ?? ""}${from?.search ?? ""}`}</p>
    </div>
  )
}

describe("invitation authentication routing", () => {
  it("sends signed-out invitees to signup and preserves the invitation ID", async () => {
    render(
      <TestAuthProvider value={createAuthValue()}>
        <MemoryRouter initialEntries={["/team/accept?invitationId=invite-123"]}>
          <Routes>
            <Route element={<RequireAuth />}>
              <Route path="/team/accept" element={<div>Accept invitation</div>} />
            </Route>
            <Route path="/signup" element={<SignupDestination />} />
          </Routes>
        </MemoryRouter>
      </TestAuthProvider>,
    )

    expect(await screen.findByRole("heading", { name: /create your account/i })).toBeInTheDocument()
    expect(screen.getByTestId("invitation-destination")).toHaveTextContent("/team/accept?invitationId=invite-123")
  })

  it("continues to send signed-out visitors to sign in for non-invitation pages", async () => {
    render(
      <TestAuthProvider value={createAuthValue()}>
        <MemoryRouter initialEntries={["/dashboard"]}>
          <Routes>
            <Route element={<RequireAuth />}>
              <Route path="/dashboard" element={<div>Dashboard</div>} />
            </Route>
            <Route path="/login" element={<h1>Sign in</h1>} />
          </Routes>
        </MemoryRouter>
      </TestAuthProvider>,
    )

    expect(await screen.findByRole("heading", { name: /sign in/i })).toBeInTheDocument()
  })
})
