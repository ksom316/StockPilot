import { describe, expect, it } from "vitest"
import { getAnalyticsDateRange } from "./analytics-period"

describe("analytics custom periods", () => {
  const now = new Date("2026-09-23T12:00:00Z")
  it("accepts multi-year historical ranges", () => {
    expect(getAnalyticsDateRange("custom", "UTC", now, "2021-09-23", "2026-09-23")).toEqual({
      startDate: "2021-09-23",
      endDate: "2026-09-23",
    })
  })
  it("rejects reversed and future ranges", () => {
    expect(getAnalyticsDateRange("custom", "UTC", now, "2026-09-24", "2026-09-23")).toBeNull()
    expect(getAnalyticsDateRange("custom", "UTC", now, "2026-09-01", "2026-09-24")).toBeNull()
  })
})
