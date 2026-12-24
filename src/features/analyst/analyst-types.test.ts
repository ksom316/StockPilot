import { describe, expect, it } from "vitest"
import { analystErrorMessage } from "@/features/analyst/analyst-types"

describe("AI Analyst error messages", () => {
  it("explains a platform-wide pause in plain language", () => {
    expect(analystErrorMessage("AI_ANALYST_DISABLED", 503)).toMatch(/temporarily turned off by the Basis team/i)
    expect(analystErrorMessage("AI_ANALYST_DISABLED", 503)).toMatch(/business data is safe/i)
  })

  it("treats the Edge Function FEATURE_DISABLED code as a platform pause", () => {
    expect(analystErrorMessage("FEATURE_DISABLED", 503)).toMatch(/temporarily paused by the Basis team/i)
    expect(analystErrorMessage("FEATURE_DISABLED", 503)).toMatch(/business data is not affected/i)
  })

  it.each([
    ["ACCESS_DENIED", 403, /unavailable for this workspace or your role/i],
    ["RATE_LIMITED", 429, /request limits have been reached/i],
    ["PROVIDER_UNAVAILABLE", 503, /temporarily unavailable/i],
    ["PROVIDER_TIMEOUT", 504, /too long to respond/i],
  ] as const)("normalizes %s without leaking backend details", (code, status, expected) => {
    expect(analystErrorMessage(code, status)).toMatch(expected)
    expect(analystErrorMessage(code, status)).not.toMatch(/postgres|secret|internal/i)
  })
})
