import { render, screen } from "@testing-library/react"
import { MemoryRouter, Route, Routes } from "react-router-dom"
import { describe, expect, it } from "vitest"

import { HomePage } from "@/pages/home-page"
import { createAuthValue, testSession, TestAuthProvider } from "@/test/auth-test-utils"

describe("HomePage", () => {
  it("communicates current Basis capabilities and exposes public actions", () => {
    render(<TestAuthProvider value={createAuthValue()}><MemoryRouter><HomePage /></MemoryRouter></TestAuthProvider>)
    expect(screen.getByRole("heading", { name: /know what is happening/i })).toBeInTheDocument()
    expect(screen.getAllByRole("link", { name: /get started/i })[0]).toHaveAttribute("href", "/signup")
    expect(screen.getByRole("link", { name: "Sign in" })).toHaveAttribute("href", "/login")
    expect(screen.getByRole("heading", { name: /built around how a business actually runs/i })).toBeInTheDocument()
    expect(screen.getByRole("heading", { name: /your business. your people. your rules./i })).toBeInTheDocument()
    expect(screen.getByText(/switch between businesses or create another workspace/i)).toBeInTheDocument()
    expect(screen.getByText(/set default permissions for roles/i)).toBeInTheDocument()
    expect(screen.getByText(/notification centre and navigation drawer/i)).toBeInTheDocument()
    expect(screen.getByText("Production")).toBeInTheDocument()
    expect(screen.getByLabelText("Basis product preview")).toBeInTheDocument()
    expect(screen.getByText("Recorded data")).toBeInTheDocument()
    expect(screen.getByText("Optional AI explanation")).toBeInTheDocument()
  })
  it("redirects an authenticated visitor from the public homepage to the dashboard", () => {
    render(<TestAuthProvider value={createAuthValue({ session: testSession })}><MemoryRouter initialEntries={["/"]}><Routes><Route element={<HomePage />} path="/" /><Route element={<h1>Dashboard</h1>} path="/dashboard" /></Routes></MemoryRouter></TestAuthProvider>)
    expect(screen.getByRole("heading", { name: "Dashboard" })).toBeInTheDocument()
  })
})
