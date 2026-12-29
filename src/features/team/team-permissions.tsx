import { useEffect, useMemo, useState } from "react"
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query"
import { Button } from "@/components/ui/button"
import { supabase } from "@/lib/supabase"

type Permission = { key: string; label: string; defaultAllowed: boolean; allowed: boolean; overridden: boolean; managerDelegatable: boolean }
type PermissionResult = { permissions: Permission[]; delegatableKeys: string[] }
const permissionKeys = ["products.view","products.manage","inventory.view","inventory.adjust","sales.view","sales.record","customers.view","customers.create","customers.manage","purchasing.view","purchasing.manage","finance.view","finance.manage","analytics.view"]
const inputClass = "size-4 rounded border-border accent-primary"

async function loadPermissions(businessId: string, userId: string): Promise<PermissionResult> {
  if (!supabase) throw new Error("Team permissions are not configured.")
  const { data, error } = await supabase.rpc("get_team_member_permissions", { p_business_id: businessId, p_user_id: userId })
  if (error) throw error
  const result = data as { permissions?: Permission[]; delegatableKeys?: string[] }
  if (!Array.isArray(result?.permissions)) throw new Error("The permission list was invalid.")
  return { permissions: result.permissions, delegatableKeys: result.delegatableKeys ?? [] }
}

export function TeamMemberPermissions({ businessId, userId, memberName, callerRole }: { businessId: string; userId: string; memberName: string; callerRole: "owner" | "manager" }) {
  const client = useQueryClient()
  const query = useQuery({ queryKey: ["team-member-permissions", businessId, userId], queryFn: () => loadPermissions(businessId, userId) })
  const [draft, setDraft] = useState<Record<string, boolean>>({})
  const [resetKeys, setResetKeys] = useState<string[]>([])
  const [message, setMessage] = useState("")
  useEffect(() => {
    if (query.data) {
      setDraft(Object.fromEntries(query.data.permissions.map((item) => [item.key, item.allowed])))
      setResetKeys([])
    }
  }, [query.data])
  const save = useMutation({
    mutationFn: async () => {
      if (!supabase) throw new Error("Team permissions are not configured.")
      const changes: Record<string, boolean | null> = {}
      for (const item of query.data?.permissions ?? []) {
        if (resetKeys.includes(item.key)) changes[item.key] = null
        else if (draft[item.key] !== item.allowed) changes[item.key] = draft[item.key]
      }
      const { error } = await supabase.rpc("set_team_member_permissions", { p_business_id: businessId, p_user_id: userId, p_permissions: changes })
      if (error) throw error
    },
    onSuccess: async () => { setMessage("Permissions saved."); setResetKeys([]); await queryClientInvalidate() },
    onError: (error) => setMessage(error instanceof Error ? error.message : "Permissions could not be saved."),
  })
  async function queryClientInvalidate() {
    await client.invalidateQueries({ queryKey: ["team-member-permissions", businessId, userId] })
    await client.invalidateQueries({ queryKey: ["team-administration", businessId] })
  }
  const changed = useMemo(() => (query.data?.permissions ?? []).some((item) => resetKeys.includes(item.key) || draft[item.key] !== item.allowed), [query.data, draft, resetKeys])
  const canEdit = (item: Permission) => callerRole === "owner" || item.managerDelegatable
  return <details className="mt-3 rounded-lg border border-border bg-background/50 p-3">
    <summary className="cursor-pointer text-sm font-medium">Manage permissions</summary>
    <div className="mt-3 space-y-3">
      {query.isLoading && <p className="text-sm text-muted-foreground">Loading permissions…</p>}
      {query.isError && <p className="text-sm text-destructive">{query.error instanceof Error ? query.error.message : "Permissions unavailable."}</p>}
      {query.data && <div className="grid gap-2 sm:grid-cols-2">
        {query.data.permissions.filter((item) => item.key !== "team.manage").map((item) => <label key={item.key} className={`flex items-start gap-2 rounded-md border border-border p-2 text-sm ${canEdit(item) ? "" : "opacity-60"}`}>
          <input className={inputClass} checked={draft[item.key] ?? item.allowed} disabled={!canEdit(item) || save.isPending} onChange={(event) => { setDraft((current) => ({ ...current, [item.key]: event.target.checked })); setResetKeys((current) => current.filter((key) => key !== item.key)); setMessage("") }} type="checkbox" />
          <span className="min-w-0"><span className="block font-medium">{item.label}</span><span className="text-xs text-muted-foreground">{item.overridden ? "Custom setting" : "Role default"}{callerRole === "manager" && !item.managerDelegatable ? " · Owner controls this" : ""}</span></span>
        </label>)}
      </div>}
      {query.data && <div className="flex flex-wrap items-center gap-2">
        <Button disabled={!changed || save.isPending} onClick={() => save.mutate()} size="sm">{save.isPending ? "Saving…" : "Save permissions"}</Button>
        <Button disabled={save.isPending || !(query.data.permissions.some((item) => item.overridden))} onClick={() => { setDraft(Object.fromEntries(query.data.permissions.map((item) => [item.key, item.defaultAllowed]))); setResetKeys(query.data.permissions.filter((item) => item.overridden).map((item) => item.key)); setMessage("") }} size="sm" variant="outline">Reset to role defaults</Button>
      </div>}
      {message && <p className="text-xs text-muted-foreground" role="status">{message}</p>}
    </div>
  </details>
}

export function TeamManagerDelegation({ businessId }: { businessId: string }) {
  const client = useQueryClient()
  const [selected, setSelected] = useState<string[]>([])
  const [message, setMessage] = useState("")
  const query = useQuery({ queryKey: ["team-manager-delegation", businessId], queryFn: async () => {
    if (!supabase) throw new Error("Team permissions are not configured.")
    const { data, error } = await supabase.rpc("get_team_member_permissions", { p_business_id: businessId, p_user_id: (await supabase.auth.getUser()).data.user?.id ?? "" })
    if (error) throw error
    return (data as { delegatableKeys?: string[] }).delegatableKeys ?? []
  } })
  useEffect(() => { if (query.data) setSelected(query.data) }, [query.data])
  const save = useMutation({ mutationFn: async () => {
    if (!supabase) throw new Error("Team permissions are not configured.")
    const { error } = await supabase.rpc("set_manager_delegatable_permissions", { p_business_id: businessId, p_permission_keys: selected })
    if (error) throw error
  }, onSuccess: async () => { setMessage("Manager delegation saved."); await client.invalidateQueries({ queryKey: ["team-manager-delegation", businessId] }) }, onError: (error) => setMessage(error instanceof Error ? error.message : "Delegation could not be saved.") })
  return <details className="rounded-xl border border-border bg-card p-4">
    <summary className="cursor-pointer font-semibold">Manager delegation</summary>
    <p className="mt-2 text-sm text-muted-foreground">Choose which permissions managers may assign to employees and cashiers. Managers cannot grant permissions outside this list.</p>
    {query.isLoading && <p className="mt-3 text-sm text-muted-foreground">Loading delegation settings…</p>}
    {query.isError && <p className="mt-3 text-sm text-destructive">Delegation settings are unavailable.</p>}
    {query.data && <div className="mt-3 grid gap-2 sm:grid-cols-2">
      {permissionKeys.map((key) => <label key={key} className="flex items-center gap-2 rounded-md border border-border p-2 text-sm">
        <input className={inputClass} checked={selected.includes(key)} disabled={save.isPending} onChange={(event) => setSelected((current) => event.target.checked ? [...current, key] : current.filter((item) => item !== key))} type="checkbox" />
        {key.replace(".", " · ").replaceAll("_", " ")}
      </label>)}
    </div>}
    <div className="mt-3 flex items-center gap-2"><Button disabled={!query.data || save.isPending || selected.slice().sort().join("|") === query.data.slice().sort().join("|")} onClick={() => save.mutate()} size="sm">{save.isPending ? "Saving…" : "Save delegation"}</Button>{message && <span className="text-xs text-muted-foreground" role="status">{message}</span>}</div>
  </details>
}
