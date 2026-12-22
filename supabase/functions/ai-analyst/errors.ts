export type ErrorCode =
  | "INVALID_REQUEST"
  | "UNAUTHENTICATED"
  | "ACCESS_DENIED"
  | "MODULE_DISABLED"
  | "AI_ANALYST_DISABLED"
  | "RATE_LIMITED"
  | "INTERNAL_ERROR"
  | "INVALID_PROVIDER_RESPONSE"
  | "AI_NOT_CONFIGURED"
  | "PROVIDER_UNAVAILABLE"
  | "PROVIDER_TIMEOUT"

export type ProviderFailureStage =
  | "body_not_json"
  | "missing_text_content"
  | "content_not_json"
  | "schema_invalid"
  | "output_truncated"
  | "output_filtered"
  | "advisor_schema_invalid"
  | "advisor_duplicate_signal_id"
  | "advisor_unknown_signal_id"
  | "advisor_invalid_evidence_reference"

export interface ProviderDiagnostics {
  failureStage?: ProviderFailureStage
  httpStatus?: number
  configuredModel?: string
  returnedModel?: string
  finishReason?: string
  responseContentType?: string
  contentLength?: number
}

export class AnalystError extends Error {
  constructor(
    public readonly status: number,
    public readonly code: ErrorCode,
    message: string,
    public readonly diagnostics?: ProviderDiagnostics,
  ) {
    super(message)
    this.name = "AnalystError"
  }
}

export function asAnalystError(error: unknown): AnalystError {
  return error instanceof AnalystError
    ? error
    : new AnalystError(500, "INTERNAL_ERROR", "The analysis could not be completed.")
}
