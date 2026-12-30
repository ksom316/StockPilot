import { useMemo, useState } from "react"
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query"
import { Button } from "@/components/ui/button"
import { supabase } from "@/lib/supabase"

type Role = "manager" | "employee" | "cashier"
type Permission = { key: string; label: string; defaultAllowed: boolean; allowed: boolean; overridden: boolean }
type RolePermissionSet = { role: Role; permissions: Permission[] }
type Result = { roles: RolePermissionSet[] }

const roleLabels: Record<Role, string> = { manager: "Manager", employee: "Employee", cashier: "Cashier" }

async function loadRolePermissions(businessId: string): Promise<Result> {
  if (!supabase) throw new Error("Team permissions are not configured.")
  const { data, error } = await supabase.rpc("get_team_role_permissions", { p_business_id: businessId })
  if (error) throw error
  const result = data as Result
  if (!Array.isArray(result?.roles)) throw new Error("The role permission list was invalid.")
  return result
}

export function TeamRolePermissions({ businessId }: { businessId: string }) {
  const query = useQuery({
    queryKey: ["team-role-permissions", businessId],
    queryFn: () => loadRolePermissions(businessId),
  })

  return (
    <section aria-labelledby="role-permissions-heading" className="rounded-xl border border-border bg-card p-5 shadow-sm sm:p-6">
      <div>
        <h2 className="font-semibold" id="role-permissions-heading">Role permissions</h2>
        <p className="mt-1 text-sm text-muted-foreground">
          Set the permissions that Managers, Employees, and Cashiers receive by default. You can still give an individual member different access below.
        </p>
      </div>
      {query.isLoading && <p className="mt-4 text-sm text-muted-foreground">Loading role permissions…</p>}
      {query.isError && <p className="mt-4 text-sm text-destructive" role="alert">{query.error instanceof Error ? query.error.message : "Role permissions are unavailable."}</p>}
      {query.data && <div className="mt-4 grid gap-3 lg:grid-cols-3">
        {query.data.roles.map((item) => (
          <RoleEditor key={`${item.role}:${JSON.stringify(item.permissions)}`} businessId={businessId} initial={item} />
        ))}
      </div>}
    </section>
  )
}

function RoleEditor({ businessId, initial }: { businessId: string; initial: RolePermissionSet }) {
  const client = useQueryClient()
  const [draft, setDraft] = useState<Record<string, boolean>>(() => Object.fromEntries(initial.permissions.map((item) => [item.key, item.allowed])))
  const [message, setMessage] = useState("")
  const [resetKeys, setResetKeys] = useState<string[]>([])
  const changed = useMemo(() => initial.permissions.some((item) => resetKeys.includes(item.key) || draft[item.key] !== item.allowed), [draft, initial.permissions, resetKeys])

  const save = useMutation({
    mutationFn: async () => {
      if (!supabase) throw new Error("Team permissions are not configured.")
      const changes: Record<string, boolean | null> = {}
      for (const item of initial.permissions) {
        if (resetKeys.includes(item.key)) changes[item.key] = null
        else if (draft[item.key] !== item.allowed) changes[item.key] = draft[item.key]
      }
      const { error } = await supabase.rpc("set_team_role_permissions", {
        p_business_id: businessId,
        p_role: initial.role,
        p_permissions: changes,
      })
      if (error) throw error
    },
    onSuccess: async () => {
      setMessage("Role permissions saved.")
      setResetKeys([])
      await client.invalidateQueries({ queryKey: ["team-role-permissions", businessId] })
      await client.invalidateQueries({ queryKey: ["team-member-permissions", businessId] })
    },
    onError: (error) => setMessage(error instanceof Error ? error.message : "Role permissions could not be saved."),
  })

  return (
    <details className="rounded-lg border border-border bg-background/50 p-3">
      <summary className="cursor-pointer font-semibold">{roleLabels[initial.role]}</summary>
      <p className="mt-1 text-xs text-muted-foreground">Default access for every {roleLabels[initial.role].toLowerCase()} in this business.</p>
      <div className="mt-3 space-y-2">
        {initial.permissions.map((item) => (
          <label key={item.key} className="flex items-start gap-2 rounded-md border border-border p-2 text-sm">
            <input
              className="mt-0.5 size-4 rounded border-border accent-primary"
              checked={draft[item.key] ?? item.allowed}
              disabled={save.isPending}
              onChange={(event) => { setDraft((current) => ({ ...current, [item.key]: event.target.checked })); setResetKeys((current) => current.filter((key) => key !== item.key)); setMessage("") }}
              type="checkbox"
            />
            <span className="min-w-0">
              <span className="block font-medium">{item.label}</span>
              <span className="text-xs text-muted-foreground">{item.overridden ? "Owner-customised role default" : "Starting default"}</span>
            </span>
          </label>
        ))}
      </div>
      <div className="mt-3 flex flex-wrap items-center gap-2">
        <Button disabled={!changed || save.isPending} onClick={() => save.mutate()} size="sm">{save.isPending ? "Saving…" : "Save role"}</Button>
        <Button
          disabled={save.isPending || !initial.permissions.some((item) => item.overridden)}
          onClick={() => {
            setDraft(Object.fromEntries(initial.permissions.map((item) => [item.key, item.defaultAllowed])))
            setResetKeys(initial.permissions.filter((item) => item.overridden).map((item) => item.key))
            setMessage("")
          }}
          size="sm"
          variant="outline"
        >Reset to starting defaults</Button>
      </div>
      {message && <p className="mt-2 text-xs text-muted-foreground" role="status">{message}</p>}
    </details>
  )
}
