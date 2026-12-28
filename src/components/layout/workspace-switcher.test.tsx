import { render, screen } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { MemoryRouter } from "react-router-dom"
import { beforeEach, describe, expect, it, vi } from "vitest"

import { WorkspaceSwitcher } from "@/components/layout/workspace-switcher"
import { TestAuthProvider, TestBusinessProvider, createAuthValue, createBusinessValue, testBusiness, testMembership, testSession, testUser } from "@/test/auth-test-utils"

describe("WorkspaceSwitcher", () => {
  beforeEach(() => {
    window.localStorage.clear()
  })

  it("shows accessible workspaces and switches the active workspace", async () => {
    const user = userEvent.setup()
    const switchBusiness = vi.fn().mockResolvedValue(undefined)
    render(<MemoryRouter><TestAuthProvider value={createAuthValue({ session: testSession, user: testUser })}><TestBusinessProvider value={createBusinessValue({ business: testBusiness, membership: testMembership, role: "owner", businesses: [{ ...testBusiness, membershipId: testMembership.id, role: "owner" }, { ...testBusiness, id: "business-2", name: "Second Workspace", membershipId: "membership-2", role: "employee" }], switchBusiness })}><WorkspaceSwitcher /></TestBusinessProvider></TestAuthProvider></MemoryRouter>)
    await user.click(screen.getByRole("button", { name: /current workspace/i }))
    expect(screen.getByRole("menuitemradio", { name: /second workspace/i })).toHaveTextContent("employee")
    await user.click(screen.getByRole("menuitemradio", { name: /second workspace/i }))
    expect(switchBusiness).toHaveBeenCalledWith("business-2")
  })

  it("renders the workspace menu outside the sidebar container", async () => {
    const user = userEvent.setup()
    render(<MemoryRouter><TestAuthProvider value={createAuthValue({ session: testSession, user: testUser })}><TestBusinessProvider value={createBusinessValue({ business: testBusiness, membership: testMembership, businesses: [{ ...testBusiness, membershipId: testMembership.id, role: "owner" }] })}><WorkspaceSwitcher /></TestBusinessProvider></TestAuthProvider></MemoryRouter>)
    await user.click(screen.getByRole("button", { name: /current workspace/i }))
    const menu = screen.getByRole("menu")
    expect(menu.parentElement).toBe(document.body)
    expect(screen.getByRole("menuitem", { name: /create business/i })).toBeVisible()
  })

  it("lets an owner dismiss the workspace hint without saving the preference", async () => {
    const user = userEvent.setup()
    render(<MemoryRouter><TestAuthProvider value={createAuthValue({ session: testSession, user: testUser })}><TestBusinessProvider value={createBusinessValue({ business: testBusiness, membership: testMembership, role: "owner", businesses: [{ ...testBusiness, membershipId: testMembership.id, role: "owner" }] })}><WorkspaceSwitcher /></TestBusinessProvider></TestAuthProvider></MemoryRouter>)
    expect(screen.getByText("Manage multiple businesses")).toBeInTheDocument()
    await user.click(screen.getByRole("button", { name: "Dismiss" }))
    expect(screen.queryByText("Manage multiple businesses")).not.toBeInTheDocument()
    expect(window.localStorage.getItem(`stockpilot.workspace-hint.${testUser.id}`)).toBeNull()
  })

  it("lets an owner permanently dismiss the workspace hint", async () => {
    const user = userEvent.setup()
    render(<MemoryRouter><TestAuthProvider value={createAuthValue({ session: testSession, user: testUser })}><TestBusinessProvider value={createBusinessValue({ business: testBusiness, membership: testMembership, role: "owner", businesses: [{ ...testBusiness, membershipId: testMembership.id, role: "owner" }] })}><WorkspaceSwitcher /></TestBusinessProvider></TestAuthProvider></MemoryRouter>)
    expect(screen.getByText("Manage multiple businesses")).toBeInTheDocument()
    await user.click(screen.getByRole("button", { name: "Don't show this again" }))
    expect(screen.queryByText("Manage multiple businesses")).not.toBeInTheDocument()
    expect(window.localStorage.getItem(`stockpilot.workspace-hint.${testUser.id}`)).toBe("dismissed")
  })

  it("exposes creation from the workspace menu", async () => {
    const user = userEvent.setup()
    render(<MemoryRouter><TestAuthProvider value={createAuthValue({ session: testSession, user: testUser })}><TestBusinessProvider value={createBusinessValue({ business: testBusiness, membership: testMembership, businesses: [{ ...testBusiness, membershipId: testMembership.id, role: "owner" }] })}><WorkspaceSwitcher collapsed /></TestBusinessProvider></TestAuthProvider></MemoryRouter>)
    await user.click(screen.getByRole("button", { name: /current workspace/i }))
    expect(screen.getByRole("menuitem", { name: /create business/i })).toHaveAttribute("href", "/businesses/new")
  })

  it("keeps each workspace's logo metadata scoped to that workspace", async () => {
    const user = userEvent.setup()
    render(<MemoryRouter><TestAuthProvider value={createAuthValue({ session: testSession, user: testUser })}><TestBusinessProvider value={createBusinessValue({ business: { ...testBusiness, logoPath: "businesses/business-1/logo-a.png" }, membership: testMembership, businesses: [{ ...testBusiness, logoPath: "businesses/business-1/logo-a.png", membershipId: testMembership.id, role: "owner" }, { ...testBusiness, id: "business-2", name: "Second Workspace", logoPath: "businesses/business-2/logo-b.png", membershipId: "membership-2", role: "employee" }] })}><WorkspaceSwitcher /></TestBusinessProvider></TestAuthProvider></MemoryRouter>)
    await user.click(screen.getByRole("button", { name: /current workspace/i }))
    expect(screen.getByRole("img", { name: "Second Workspace logo" })).toBeInTheDocument()
  })
})
