import { Check, ChevronDown, Plus } from "lucide-react"
import { useEffect, useRef, useState } from "react"
import { createPortal } from "react-dom"
import { Link } from "react-router-dom"

import { BusinessLogo } from "@/components/branding/business-logo"
import { useBusiness } from "@/features/business/business-context"
import { useAuth } from "@/features/auth/auth-context"
import { cn } from "@/lib/utils"
import { supabase } from "@/lib/supabase"

export function WorkspaceSwitcher({ collapsed = false }: { collapsed?: boolean }) {
  const { business, businesses, switchBusiness } = useBusiness()
  const { user } = useAuth()
  const [open, setOpen] = useState(false)
  const [isSwitching, setIsSwitching] = useState(false)
  const [showHint, setShowHint] = useState(false)
  const [hintSaveError, setHintSaveError] = useState("")
  const [hintPosition, setHintPosition] = useState<{ top: number; left: number } | null>(null)
  const [menuPosition, setMenuPosition] = useState<{ top: number; left: number } | null>(null)
  const ref = useRef<HTMLDivElement>(null)
  const menuRef = useRef<HTMLDivElement>(null)
  const triggerRef = useRef<HTMLButtonElement>(null)

  useEffect(() => {
    const isOwner = businesses.length > 0 && businesses.find((item) => item.id === business?.id)?.role === "owner"
    const preferenceKey = `stockpilot.workspace-hint.${user?.id ?? "account"}`
    let active = true
    // eslint-disable-next-line react-hooks/set-state-in-effect
    setShowHint(false)
    setHintSaveError("")
    if (!isOwner || !user?.id) return () => { active = false }

    try {
      if (window.localStorage.getItem(preferenceKey) === "dismissed") {
        setShowHint(false)
        return () => { active = false }
      }
    } catch {
      // The account preference below remains the source of truth.
    }

    if (!supabase) {
      setShowHint(true)
      return () => { active = false }
    }

    void supabase.from("account_preferences")
      .select("workspace_hint_dismissed")
      .eq("user_id", user.id)
      .maybeSingle()
      .then(({ data, error }) => {
        if (!active) return
        if (error) {
          setShowHint(true)
          return
        }
        const dismissed = data?.workspace_hint_dismissed === true
        if (dismissed) {
          try { window.localStorage.setItem(preferenceKey, "dismissed") } catch { /* account preference is already saved */ }
        }
        setShowHint(!dismissed)
      })

    return () => { active = false }
  }, [business?.id, businesses, user?.id])

  useEffect(() => {
    if (!showHint || collapsed) return
    const updatePosition = () => {
      const trigger = triggerRef.current
      if (!trigger || trigger.getClientRects().length === 0) { setHintPosition(null); return }
      const rect = trigger.getBoundingClientRect()
      const width = Math.min(256, window.innerWidth - 32)
      setHintPosition({
        top: Math.min(rect.bottom + 8, Math.max(16, window.innerHeight - 132)),
        left: Math.min(Math.max(16, rect.left), window.innerWidth - width - 16),
      })
    }
    const frame = window.requestAnimationFrame(updatePosition)
    window.addEventListener("resize", updatePosition)
    window.addEventListener("scroll", updatePosition, true)
    return () => {
      window.cancelAnimationFrame(frame)
      window.removeEventListener("resize", updatePosition)
      window.removeEventListener("scroll", updatePosition, true)
    }
  }, [showHint, collapsed])

  useEffect(() => {
    if (!open) return
    const updatePosition = () => {
      const trigger = triggerRef.current
      if (!trigger || trigger.getClientRects().length === 0) { setMenuPosition(null); return }
      const rect = trigger.getBoundingClientRect()
      const width = Math.min(256, window.innerWidth - 16)
      const left = Math.min(Math.max(8, rect.left), window.innerWidth - width - 8)
      const estimatedHeight = Math.min(320, window.innerHeight - 32)
      const top = rect.bottom + estimatedHeight + 8 > window.innerHeight
        ? Math.max(8, rect.top - estimatedHeight - 8)
        : rect.bottom + 8
      setMenuPosition({ top, left })
    }
    const frame = window.requestAnimationFrame(updatePosition)
    window.addEventListener("resize", updatePosition)
    window.addEventListener("scroll", updatePosition, true)
    return () => {
      window.cancelAnimationFrame(frame)
      window.removeEventListener("resize", updatePosition)
      window.removeEventListener("scroll", updatePosition, true)
    }
  }, [open])

  useEffect(() => {
    if (!open) return
    const close = (event: MouseEvent) => {
      const target = event.target as Node
      if (!ref.current?.contains(target) && !menuRef.current?.contains(target)) setOpen(false)
    }
    const escape = (event: KeyboardEvent) => { if (event.key === "Escape") setOpen(false) }
    document.addEventListener("mousedown", close)
    document.addEventListener("keydown", escape)
    return () => { document.removeEventListener("mousedown", close); document.removeEventListener("keydown", escape) }
  }, [open])

  if (!business) return null
  const choose = async (id: string) => {
    if (id === business.id) { setOpen(false); return }
    setIsSwitching(true)
    try { await switchBusiness(id); setOpen(false) } catch { /* the provider re-resolves the last valid workspace */ } finally { setIsSwitching(false) }
  }
  const dismissHint = () => setShowHint(false)
  const dismissHintPermanently = async () => {
    if (!user?.id) return
    setHintSaveError("")
    if (!supabase) {
      try { window.localStorage.setItem(`stockpilot.workspace-hint.${user.id}`, "dismissed") } catch { /* local fallback */ }
      setShowHint(false)
      return
    }
    const { error } = await supabase.from("account_preferences").upsert(
      { user_id: user.id, workspace_hint_dismissed: true },
      { onConflict: "user_id" },
    )
    if (error) {
      setHintSaveError("We couldn't save this to your account. Please try again.")
      return
    }
    try { window.localStorage.setItem(`stockpilot.workspace-hint.${user.id}`, "dismissed") } catch { /* account preference is already saved */ }
    setShowHint(false)
  }

  return <div className="relative min-w-0" ref={ref}>
    <button ref={triggerRef} aria-expanded={open} aria-haspopup="menu" aria-label={`Current workspace: ${business.name}`} className={cn("flex w-full items-center gap-2 rounded-md p-1.5 text-left outline-none hover:bg-sidebar-accent focus-visible:ring-2 focus-visible:ring-sidebar-ring", collapsed && "justify-center")} onClick={() => setOpen((value) => !value)} type="button">
      <BusinessLogo className="size-6" iconId={business.iconId} name={business.name} path={business.logoPath} />
      {!collapsed && <><span className="min-w-0 flex-1 truncate text-xs text-sidebar-muted-foreground" title={business.name}>{business.name}</span><ChevronDown aria-hidden="true" className="size-3.5 shrink-0 text-sidebar-muted-foreground" /></>}
    </button>
    {showHint && !collapsed && hintPosition && createPortal(
      <div className="pointer-events-auto fixed z-[100] w-64 max-w-[calc(100vw-2rem)] rounded-lg border border-primary/20 bg-card p-3 text-foreground shadow-xl" style={{ top: hintPosition.top, left: hintPosition.left }}>
        <p className="text-sm font-medium">Manage multiple businesses</p>
        <p className="mt-1 break-words text-xs leading-5 text-muted-foreground">Switch workspaces or create another business here.</p>
        <div className="mt-2 flex flex-wrap items-center justify-end gap-3">
          <button className="text-xs font-medium text-muted-foreground hover:text-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring" onClick={dismissHint} type="button">Dismiss</button>
          <button className="text-xs font-medium text-primary underline-offset-4 hover:underline focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring" onClick={dismissHintPermanently} type="button">Don't show this again</button>
        </div>
        {hintSaveError && <p className="mt-2 text-xs text-destructive" role="alert">{hintSaveError}</p>}
      </div>,
      document.body,
    )}
    {open && menuPosition && createPortal(
      <div
        ref={menuRef}
        className="fixed z-[110] w-64 max-w-[calc(100vw-1rem)] overflow-y-auto rounded-lg border border-sidebar-border bg-sidebar p-1.5 text-sidebar-foreground shadow-xl"
        role="menu"
        style={{ top: menuPosition.top, left: menuPosition.left, maxHeight: `calc(100dvh - ${menuPosition.top}px - 8px)` }}
      >
        <p className="px-2.5 py-1.5 text-xs font-medium text-sidebar-muted-foreground">Your workspaces</p>
        {businesses.map((item) => <button aria-checked={item.id === business.id} className="flex w-full items-center gap-2 rounded-md px-2.5 py-2 text-left text-sm hover:bg-sidebar-accent disabled:opacity-60" disabled={isSwitching} key={item.id} onClick={() => void choose(item.id)} role="menuitemradio" type="button"><BusinessLogo className="size-6" iconId={item.iconId} name={item.name} path={item.logoPath} /><span className="min-w-0 flex-1"><span className="block truncate">{item.name}</span><span className="block text-xs text-sidebar-muted-foreground capitalize">{item.role}</span></span>{item.id === business.id && <Check aria-hidden="true" className="size-4 shrink-0 text-sidebar-primary" />}</button>)}
        <div className="my-1 border-t border-sidebar-border" />
        <Link className="flex items-center gap-2 rounded-md px-2.5 py-2 text-sm hover:bg-sidebar-accent" onClick={() => setOpen(false)} role="menuitem" to="/businesses/new"><Plus aria-hidden="true" className="size-4" />Create business</Link>
      </div>,
      document.body,
    )}
  </div>
}
