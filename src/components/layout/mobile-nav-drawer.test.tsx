import { render, screen } from "@testing-library/react"
import { MemoryRouter } from "react-router-dom"
import { describe, expect, it, vi } from "vitest"

import { MobileNavDrawer } from "@/components/layout/mobile-nav-drawer"

describe("MobileNavDrawer notifications", () => {
  it("shows notifications and the unread count", () => {
    render(
      <MemoryRouter>
        <MobileNavDrawer
          businessName="Test business"
          groups={[]}
          onClose={vi.fn()}
          open
          unreadNotificationCount={3}
        />
      </MemoryRouter>,
    )

    expect(screen.getByRole("link", { name: "Notifications, 3 unread" })).toHaveAttribute("href", "/notifications")
    expect(screen.getByText("3 unread")).toBeInTheDocument()
  })

  it("shows notifications without an unread badge when there are no unread items", () => {
    render(
      <MemoryRouter>
        <MobileNavDrawer
          businessName="Test business"
          groups={[]}
          onClose={vi.fn()}
          open
          unreadNotificationCount={0}
        />
      </MemoryRouter>,
    )

    expect(screen.getByRole("link", { name: "Notifications" })).toHaveAttribute("href", "/notifications")
    expect(screen.queryByText("0 unread")).not.toBeInTheDocument()
  })
})
