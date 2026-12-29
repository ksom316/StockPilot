import { useEffect, useMemo, useState } from "react"
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query"
import { Button } from "@/components/ui/button"
import { supabase } from "@/lib/supabase"

type Permission = { key: string; label: string; defaultAllowed: boolean; allowed: boolean; overridden: boolean; managerDelegatable: boolean }
type PermissionResult = { permissions: Permission[]; delegatableKeys: string[] }
const permissionKeys = ["products.view","products.manage","inventory.view","inventory.adjust","sales.view","sales.record","customers.view","customers.create","customers.manage","purchasing.view","purchasing.record","purchasing.manage","finance.view","finance.manage","analytics.view","ai_analyst.view"]
const inputClass = "size-4 rounded border-border accent-primary"
const permissionLabels: Record<string, string> = { "products.view": "View products", "products.manage": "Manage products", "inventory.view": "View stock", "inventory.adjust": "Adjust stock", "sales.view": "View sales", "sales.record": "Record sales", "customers.view": "View customers", "customers.create": "Add customers", "customers.manage": "Manage customers", "purchasing.view": "View purchasing", "purchasing.record": "Record purchases", "purchasing.manage": "Manage suppliers and purchasing", "finance.view": "View finances", "finance.manage": "Manage expenses", "analytics.view": "View analytics", "ai_analyst.view": "Use AI Analyst" }

async function loadPermissions(businessId: string, userId: string): Promise<PermissionResult> {
  if (!supabase) throw new Error("Team permissions are not configured.")
  const { data, error } = await supabase.rpc("get_team_member_permissions", { p_business_id: businessId, p_user_id: userId })
  if (error) throw error
  const result = data as { permissions?: Permission[]; delegatableKeys?: string[] }
  if (!Array.isArray(result?.permissions)) throw new Error("The permission list was invalid.")
  return { permissions: result.permissions, delegatableKeys: result.delegatableKeys ?? [] }
}

export function TeamMemberPermissions({ businessId, userId, memberName, callerRole }: { businessId: string; userId: string; memberName: string; callerRole: "owner" | "manager" }) {
  const query = useQuery({ queryKey: ["team-member-permissions", businessId, userId], queryFn: () => loadPermissions(businessId, userId) })
  return <details className="mt-3 rounded-lg border border-border bg-background/50 p-3">
    <summary className="cursor-pointer text-sm font-medium">Manage permissions</summary>
    <div className="mt-3">
      {query.isLoading && <p className="text-sm text-muted-foreground">Loading permissions…</p>}
      {query.isError && <p className="text-sm text-destructive">{query.error instanceof Error ? query.error.message : "Permissions unavailable."}</p>}
      {query.data && <PermissionEditor businessId={businessId} callerRole={callerRole} data={query.data} memberName={memberName} userId={userId} />}
    </div>
  </details>
}

function PermissionEditor({ businessId, userId, memberName, callerRole, data }: { businessId: string; userId: string; memberName: string; callerRole: "owner" | "manager"; data: PermissionResult }) {
  const client = useQueryClient()
  const [draft, setDraft] = useState<Record<string, boolean>>(() => Object.fromEntries(data.permissions.map((item) => [item.key, item.allowed])))
  const [resetKeys, setResetKeys] = useState<string[]>([])
  useEffect(() => { setDraft(Object.fromEntries(data.permissions.map((item) => [item.key, item.allowed]))); setResetKeys([]) }, [data])
  const [message, setMessage] = useState("")
  const changed = useMemo(() => data.permissions.some((item) => resetKeys.includes(item.key) || draft[item.key] !== item.allowed), [data.permissions, draft, resetKeys])
  const save = useMutation({ mutationFn: async () => {
    if (!supabase) throw new Error("Team permissions are not configured.")
    const changes: Record<string, boolean | null> = {}
    for (const item of data.permissions) {
      if (resetKeys.includes(item.key)) changes[item.key] = null
      else if (draft[item.key] !== item.allowed) changes[item.key] = draft[item.key]
    }
    const { error } = await supabase.rpc("set_team_member_permissions", { p_business_id: businessId, p_user_id: userId, p_permissions: changes })
    if (error) throw error
  }, onSuccess: async () => {
    setMessage(`Permissions saved for ${memberName}.`)
    await client.invalidateQueries({ queryKey: ["team-member-permissions", businessId, userId] })
    await client.invalidateQueries({ queryKey: ["team-administration", businessId] })
  }, onError: (error) => setMessage(error instanceof Error ? error.message : "Permissions could not be saved.") })
  return <div className="space-y-3">
    <div className="grid gap-2 sm:grid-cols-2">
      {data.permissions.filter((item) => callerRole === "owner" || item.key !== "team.manage").map((item) => {
        const canEdit = callerRole === "owner" || item.managerDelegatable
        return <label key={item.key} className={`flex items-start gap-2 rounded-md border border-border p-2 text-sm ${canEdit ? "" : "opacity-60"}`}>
          <input className={inputClass} checked={draft[item.key] ?? item.allowed} disabled={!canEdit || save.isPending} onChange={(event) => { setDraft((current) => ({ ...current, [item.key]: event.target.checked })); setResetKeys((current) => current.filter((key) => key !== item.key)); setMessage("") }} type="checkbox" />
          <span className="min-w-0"><span className="block font-medium">{item.label}</span><span className="text-xs text-muted-foreground">{item.overridden ? "Custom setting" : "Role default"}{callerRole === "manager" && !item.managerDelegatable ? " · Owner controls this" : ""}</span></span>
        </label>
      })}
    </div>
    <div className="flex flex-wrap items-center gap-2">
      <Button disabled={!changed || save.isPending} onClick={() => save.mutate()} size="sm">{save.isPending ? "Saving…" : "Save permissions"}</Button>
      <Button disabled={save.isPending || !data.permissions.some((item) => item.overridden)} onClick={() => { setDraft(Object.fromEntries(data.permissions.map((item) => [item.key, item.defaultAllowed]))); setResetKeys(data.permissions.filter((item) => item.overridden).map((item) => item.key)); setMessage("") }} size="sm" variant="outline">Reset to role defaults</Button>
    </div>
    {message && <p className="text-xs text-muted-foreground" role="status">{message}</p>}
  </div>
}

export function TeamManagerDelegation({ businessId }: { businessId: string }) {
  const query = useQuery({ queryKey: ["team-manager-delegation", businessId], queryFn: async () => {
    if (!supabase) throw new Error("Team permissions are not configured.")
    const { data, error } = await supabase.rpc("get_team_manager_delegatable_permissions", { p_business_id: businessId })
    if (error) throw error
    return Array.isArray(data) ? data as string[] : []
  } })
  return <details className="rounded-xl border border-border bg-card p-4">
    <summary className="cursor-pointer font-semibold">Manager delegation</summary>
    <p className="mt-2 text-sm text-muted-foreground">Choose which permissions managers may assign to employees and cashiers. Managers cannot grant permissions outside this list.</p>
    {query.isLoading && <p className="mt-3 text-sm text-muted-foreground">Loading delegation settings…</p>}
    {query.isError && <p className="mt-3 text-sm text-destructive">Delegation settings are unavailable.</p>}
    {query.data && <DelegationEditor businessId={businessId} initialKeys={query.data} />}
  </details>
}

function DelegationEditor({ businessId, initialKeys }: { businessId: string; initialKeys: string[] }) {
  const client = useQueryClient()
  const [selected, setSelected] = useState<string[]>(() => initialKeys)
  useEffect(() => setSelected(initialKeys), [initialKeys])
  const [message, setMessage] = useState("")
  const save = useMutation({ mutationFn: async () => {
    if (!supabase) throw new Error("Team permissions are not configured.")
    const { error } = await supabase.rpc("set_manager_delegatable_permissions", { p_business_id: businessId, p_permission_keys: selected })
    if (error) throw error
  }, onSuccess: async () => {
    setMessage("Manager delegation saved.")
    await client.invalidateQueries({ queryKey: ["team-manager-delegation", businessId] })
    await client.invalidateQueries({ queryKey: ["team-member-permissions", businessId] })
  }, onError: (error) => setMessage(error instanceof Error ? error.message : "Delegation could not be saved.") })
  const same = selected.slice().sort().join("|") === initialKeys.slice().sort().join("|")
  return <div className="mt-3 space-y-3">
    <div className="grid gap-2 sm:grid-cols-2">
      {permissionKeys.map((key) => <label key={key} className="flex items-center gap-2 rounded-md border border-border p-2 text-sm">
        <input className={inputClass} checked={selected.includes(key)} disabled={save.isPending} onChange={(event) => setSelected((current) => event.target.checked ? [...current, key] : current.filter((item) => item !== key))} type="checkbox" />
        {permissionLabels[key] ?? key}
      </label>)}
    </div>
    <div className="flex items-center gap-2"><Button disabled={save.isPending || same} onClick={() => save.mutate()} size="sm">{save.isPending ? "Saving…" : "Save delegation"}</Button>{message && <span className="text-xs text-muted-foreground" role="status">{message}</span>}</div>
  </div>
}
