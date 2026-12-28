import { supabase } from "@/lib/supabase"

export async function fetchBusinessActorLabels(businessId: string, userIds: Array<string | null | undefined>): Promise<Map<string, string>> {
  const ids = [...new Set(userIds.filter((id): id is string => Boolean(id)))]
  if (!ids.length || !supabase) return new Map()
  const result = await supabase.rpc("get_business_actor_labels", { p_business_id: businessId, p_user_ids: ids })
  if (!result) return new Map()
  const { data, error } = result
  // Actor names are supplementary; keep record history available if the lookup
  // function has not been migrated yet or is temporarily unavailable.
  if (error) return new Map()
  return new Map((data ?? []).map((row: { user_id: string; actor_label: string }) => [row.user_id, row.actor_label]))
}
