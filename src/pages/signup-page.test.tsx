import { render, screen } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { MemoryRouter } from "react-router-dom"
import { describe, expect, it, vi } from "vitest"

import { SignupPage } from "@/pages/signup-page"
import { createAuthValue, TestAuthProvider } from "@/test/auth-test-utils"

function renderSignup(signUp = vi.fn(), initialEntry = "/signup") {
  render(
    <TestAuthProvider value={createAuthValue({ signUp })}>
      <MemoryRouter initialEntries={[initialEntry]}><SignupPage /></MemoryRouter>
    </TestAuthProvider>,
  )
  return signUp
}

describe("SignupPage", () => {
  it("shows required field and password length validation", async () => {
    const user = userEvent.setup()
    const signUp = renderSignup()

    await user.click(screen.getByRole("button", { name: /create account/i }))

    expect(screen.getByText("Enter your full name.")).toBeInTheDocument()
    expect(screen.getByText("Enter your email address.")).toBeInTheDocument()
    expect(screen.getByText("Create a password.")).toBeInTheDocument()
    expect(signUp).not.toHaveBeenCalled()
  })

  it("rejects mismatched passwords before calling Supabase", async () => {
    const user = userEvent.setup()
    const signUp = renderSignup()

    await user.type(screen.getByLabelText(/full name/i), "Alex Morgan")
    await user.type(screen.getByLabelText(/^email$/i), "alex@example.com")
    await user.type(screen.getByLabelText(/^password$/i), "password-one")
    await user.type(screen.getByLabelText(/confirm password/i), "password-two")
    await user.click(screen.getByRole("button", { name: /create account/i }))

    expect(screen.getByText("Passwords do not match.")).toBeInTheDocument()
    expect(signUp).not.toHaveBeenCalled()
  })

  it("preserves an invitation destination through email confirmation instead of sending the invitee to onboarding", async () => {
    const user = userEvent.setup()
    const signUp = vi.fn().mockResolvedValue({ confirmationRequired: true, email: "alex@example.com" })
    renderSignup(signUp, "/signup?redirectTo=%2Fteam%2Faccept%3FinvitationId%3Dinvite-123")

    expect(screen.getByText(/join the business without creating your own/i)).toBeInTheDocument()
    await user.type(screen.getByLabelText(/full name/i), "Alex Morgan")
    await user.type(screen.getByLabelText(/^email$/i), "alex@example.com")
    await user.type(screen.getByLabelText(/^password$/i), "password-one")
    await user.type(screen.getByLabelText(/confirm password/i), "password-one")
    await user.click(screen.getByRole("button", { name: /create account/i }))

    expect(await screen.findByRole("heading", { name: /check your email/i })).toBeInTheDocument()
    expect(signUp).toHaveBeenCalledWith(
      "Alex Morgan",
      "alex@example.com",
      "password-one",
      "https://basis-1.vercel.app/team/accept?invitationId=invite-123",
    )
  })

  it("shows the confirmation state when no session is returned for a regular signup", async () => {
    const user = userEvent.setup()
    const signUp = vi.fn().mockResolvedValue({ confirmationRequired: true, email: "alex@example.com" })
    renderSignup(signUp)

    await user.type(screen.getByLabelText(/full name/i), "Alex Morgan")
    await user.type(screen.getByLabelText(/^email$/i), "alex@example.com")
    await user.type(screen.getByLabelText(/^password$/i), "password-one")
    await user.type(screen.getByLabelText(/confirm password/i), "password-one")
    await user.click(screen.getByRole("button", { name: /create account/i }))

    expect(await screen.findByRole("heading", { name: /check your email/i })).toBeInTheDocument()
    expect(screen.getByText("alex@example.com")).toBeInTheDocument()
    expect(signUp).toHaveBeenCalledWith("Alex Morgan", "alex@example.com", "password-one", "https://basis-1.vercel.app/dashboard")
  })
})
