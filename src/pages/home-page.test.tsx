import { render, screen } from "@testing-library/react"
import { MemoryRouter, Route, Routes } from "react-router-dom"
import { describe, expect, it } from "vitest"

import { HomePage } from "@/pages/home-page"
import { createAuthValue, testSession, TestAuthProvider } from "@/test/auth-test-utils"

describe("HomePage", () => {
  it("communicates the product direction and exposes public actions", () => {
    render(<TestAuthProvider value={createAuthValue()}><MemoryRouter><HomePage /></MemoryRouter></TestAuthProvider>)
    expect(screen.getByRole("heading", { name: /know what is happening/i })).toBeInTheDocument()
    expect(screen.getAllByRole("link", { name: /get started/i })[0]).toHaveAttribute("href", "/signup")
    expect(screen.getByRole("link", { name: "Sign in" })).toHaveAttribute("href", "/login")
    expect(screen.getByRole("heading", { name: /built around how a business actually runs/i })).toBeInTheDocument()
    expect(screen.getByRole("heading", { name: /built for products, services, or both/i })).toBeInTheDocument()
    expect(screen.getByText(/service management is part of our upcoming product direction/i)).toBeInTheDocument()
    expect(screen.getByText(/these service workflows are planned additions/i)).toBeInTheDocument()
    expect(screen.getByLabelText("Basis product preview")).toBeInTheDocument()
    expect(screen.getByText("Recorded data")).toBeInTheDocument()
    expect(screen.getByText("Optional AI explanation")).toBeInTheDocument()
  })
  it("redirects an authenticated visitor from the public homepage to the dashboard", () => {
    render(<TestAuthProvider value={createAuthValue({ session: testSession })}><MemoryRouter initialEntries={["/"]}><Routes><Route element={<HomePage />} path="/" /><Route element={<h1>Dashboard</h1>} path="/dashboard" /></Routes></MemoryRouter></TestAuthProvider>)
    expect(screen.getByRole("heading", { name: "Dashboard" })).toBeInTheDocument()
  })
})
