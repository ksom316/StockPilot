import { Bell, X } from "lucide-react"
import { useEffect, useLayoutEffect, useRef, useState } from "react"
import { Link } from "react-router-dom"

import type { NavGroup } from "@/components/layout/nav-config"
import { BrandMark } from "@/components/brand/brand-mark"
import { NavList } from "@/components/layout/nav-list"
import { Button } from "@/components/ui/button"
import { cn } from "@/lib/utils"

interface MobileNavDrawerProps {
  open: boolean
  groups: NavGroup[]
  businessName: string
  unreadNotificationCount: number
  onClose: () => void
}

/**
 * Slide-in navigation drawer used on mobile/tablet in place of the persistent sidebar.
 * Stays mounted through its own exit transition (driven by `transitionend`, not a fixed
 * timer) so opening/closing animates smoothly while still respecting reduced-motion.
 */
export function MobileNavDrawer({ open, groups, businessName, unreadNotificationCount, onClose }: MobileNavDrawerProps) {
  const panelRef = useRef<HTMLElement>(null)
  const openerRef = useRef<HTMLElement | null>(null)
  const [prevOpen, setPrevOpen] = useState(open)
  const [mounted, setMounted] = useState(open)
  const [entered, setEntered] = useState(false)

  // Mount/begin-exit are derived synchronously from the `open` prop (React's documented
  // "adjust state during render" pattern) so they take effect in the same render as the
  // prop change; the enter transition itself still needs a frame delay, handled below.
  if (open !== prevOpen) {
    setPrevOpen(open)
    if (open) setMounted(true)
    else if (!entered) setMounted(false)
    else setEntered(false)
  }

  useEffect(() => {
    if (open) openerRef.current = document.activeElement instanceof HTMLElement ? document.activeElement : null
  }, [open])

  useEffect(() => {
    if (!open || !mounted) return
    const raf = requestAnimationFrame(() => setEntered(true))
    return () => cancelAnimationFrame(raf)
  }, [open, mounted])

  useEffect(() => {
    if (!open) return
    const handleKeyDown = (event: KeyboardEvent) => {
      if (event.key === "Escape") onClose()
    }
    document.addEventListener("keydown", handleKeyDown)
    return () => document.removeEventListener("keydown", handleKeyDown)
  }, [open, onClose])

  // Freeze the document while the modal drawer is open. Fixed positioning (rather
  // than overflow:hidden alone) also prevents background touch scrolling on iOS.
  useLayoutEffect(() => {
    if (!open) return

    const scrollY = window.scrollY
    const body = document.body
    const previousStyles = {
      position: body.style.position,
      top: body.style.top,
      left: body.style.left,
      right: body.style.right,
      width: body.style.width,
      overflow: body.style.overflow,
    }

    body.style.position = "fixed"
    body.style.top = `-${scrollY}px`
    body.style.left = "0"
    body.style.right = "0"
    body.style.width = "100%"
    body.style.overflow = "hidden"

    return () => {
      body.style.position = previousStyles.position
      body.style.top = previousStyles.top
      body.style.left = previousStyles.left
      body.style.right = previousStyles.right
      body.style.width = previousStyles.width
      body.style.overflow = previousStyles.overflow
      window.scrollTo(0, scrollY)
    }
  }, [open])

  useLayoutEffect(() => {
    if (!open) return
    const panel = panelRef.current
    if (!panel) return

    const focusable = () => Array.from(panel.querySelectorAll<HTMLElement>(
      'a[href],button:not([disabled]),input:not([disabled]),[tabindex]:not([tabindex="-1"])',
    ))
    ;(focusable()[0] ?? panel).focus()

    const trapTab = (event: KeyboardEvent) => {
      if (event.key !== "Tab") return
      const controls = focusable()
      if (controls.length === 0) return
      const first = controls[0]
      const last = controls[controls.length - 1]
      if (event.shiftKey && (document.activeElement === first || !panel.contains(document.activeElement))) {
        event.preventDefault()
        last.focus()
      } else if (!event.shiftKey && (document.activeElement === last || !panel.contains(document.activeElement))) {
        event.preventDefault()
        first.focus()
      }
    }
    document.addEventListener("keydown", trapTab)
    return () => {
      document.removeEventListener("keydown", trapTab)
      if (openerRef.current?.isConnected) openerRef.current.focus()
    }
  }, [open])

  const handlePanelTransitionEnd = (event: React.TransitionEvent<HTMLElement>) => {
    if (event.target !== event.currentTarget || event.propertyName !== "transform") return
    if (!entered) setMounted(false)
  }

  if (!mounted) return null

  return (
    <div className={cn("fixed inset-0 z-50 flex overflow-hidden overscroll-none lg:hidden", !open && "pointer-events-none")} role="presentation">
      <button
        aria-hidden="true"
        className={cn("absolute inset-0 bg-foreground/40 transition-opacity duration-200 ease-out", entered ? "opacity-100" : "opacity-0")}
        onClick={onClose}
        tabIndex={-1}
        type="button"
      />
      <section
        aria-label="Mobile navigation"
        aria-modal="true"
        className={cn(
          "relative flex h-dvh max-h-dvh min-h-0 w-72 max-w-[85vw] shrink-0 flex-col overflow-hidden bg-sidebar text-sidebar-foreground shadow-xl outline-none transition-transform duration-200 ease-out",
          entered ? "translate-x-0" : "-translate-x-full",
        )}
        onTransitionEnd={handlePanelTransitionEnd}
        ref={panelRef}
        role="dialog"
        tabIndex={-1}
      >
        <div className="flex shrink-0 items-center justify-between border-b border-sidebar-border bg-sidebar px-4 py-4">
          <div className="flex min-w-0 items-center gap-2">
            <BrandMark className="size-8 shrink-0 rounded-md" decorative />
            <div className="min-w-0">
              <p className="text-sm font-semibold tracking-tight text-sidebar-accent-foreground">Basis</p>
              <p className="truncate text-xs text-sidebar-muted-foreground" title={businessName}>{businessName}</p>
            </div>
          </div>
          <Button aria-label="Close navigation menu" className="shrink-0 text-sidebar-foreground hover:bg-sidebar-accent hover:text-sidebar-accent-foreground" onClick={onClose} size="icon" variant="ghost">
            <X aria-hidden="true" className="size-4" />
          </Button>
        </div>
        <div className="shrink-0 border-b border-sidebar-border p-2">
          <Link
            aria-label={`Notifications${unreadNotificationCount ? `, ${unreadNotificationCount} unread` : ""}`}
            className="flex items-center gap-3 rounded-md px-3 py-2.5 text-sm font-medium text-sidebar-foreground transition-colors hover:bg-sidebar-accent hover:text-sidebar-accent-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-sidebar-ring"
            onClick={onClose}
            to="/notifications"
          >
            <span className="relative flex size-5 shrink-0 items-center justify-center">
              <Bell aria-hidden="true" className="size-4" />
              {unreadNotificationCount > 0 && (
                <span aria-hidden="true" className="absolute -right-2 -top-1 flex size-4 items-center justify-center rounded-full bg-primary text-[10px] font-semibold text-primary-foreground">
                  {unreadNotificationCount > 9 ? "9+" : unreadNotificationCount}
                </span>
              )}
            </span>
            <span className="flex-1">Notifications</span>
            {unreadNotificationCount > 0 && (
              <span className="text-xs text-sidebar-muted-foreground">{unreadNotificationCount} unread</span>
            )}
          </Link>
        </div>
        <NavList groups={groups} onNavigate={onClose} />
      </section>
    </div>
  )
}
