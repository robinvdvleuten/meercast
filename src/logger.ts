export type LogDetails = Record<string, unknown>;

const LOG_PREFIX = "[meercast]";
const REDACTED_VALUE = "[redacted]";

function isSensitiveKey(key: string): boolean {
  const normalizedKey = key.toLowerCase();

  return (
    normalizedKey.includes("token") ||
    normalizedKey.includes("secret") ||
    normalizedKey.includes("payload") ||
    normalizedKey.includes("uri") ||
    normalizedKey.includes("url")
  );
}

function isIdKey(key: string): boolean {
  const normalizedKey = key.toLowerCase();

  return normalizedKey === "id" || normalizedKey.endsWith("id");
}

export function redactId(id: string | null | undefined): string | null {
  if (!id) {
    return null;
  }

  if (id.length <= 6) {
    return REDACTED_VALUE;
  }

  return `${id.slice(0, 4)}...${id.slice(-2)}`;
}

const HTTP_STATUS_MESSAGES: Record<number, string> = {
  401: "The Jellyfin session is no longer valid. Sign in again.",
  403: "The Jellyfin server refused this request.",
  404: "The Jellyfin server could not find the requested item.",
};

/** Reads `error.response.status` from axios-shaped errors, if present. */
function httpStatusOf(error: unknown): number | null {
  if (typeof error !== "object" || error === null || !("response" in error)) {
    return null;
  }

  const response = (error as { response?: unknown }).response;

  if (
    typeof response !== "object" ||
    response === null ||
    !("status" in response)
  ) {
    return null;
  }

  const status = (response as { status?: unknown }).status;

  return typeof status === "number" ? status : null;
}

export function errorMessage(
  error: unknown,
  fallback = "Unknown error",
): string {
  const status = httpStatusOf(error);

  if (status !== null) {
    if (HTTP_STATUS_MESSAGES[status]) {
      return HTTP_STATUS_MESSAGES[status];
    }

    return status >= 500
      ? `The Jellyfin server returned an error (${status}).`
      : `The Jellyfin server rejected the request (${status}).`;
  }

  if (typeof error === "string" && error) {
    return error;
  }

  return error instanceof Error ? error.message : fallback;
}

function sanitizeValue(key: string, value: unknown): unknown {
  if (value === null || value === undefined) {
    return value;
  }

  if (isSensitiveKey(key)) {
    return REDACTED_VALUE;
  }

  if (isIdKey(key) && typeof value === "string") {
    return redactId(value);
  }

  if (value instanceof Error) {
    return errorMessage(value);
  }

  if (Array.isArray(value)) {
    return value.map((item) => sanitizeValue(key, item));
  }

  if (typeof value === "object") {
    return sanitizeDetails(value as LogDetails);
  }

  return value;
}

function sanitizeDetails(details: LogDetails): LogDetails {
  return Object.fromEntries(
    Object.entries(details).map(([key, value]) => [
      key,
      sanitizeValue(key, value),
    ]),
  );
}

function writeLog(
  method: "error" | "log" | "warn",
  event: string,
  details?: LogDetails,
) {
  if (details) {
    console[method](LOG_PREFIX, event, sanitizeDetails(details));
    return;
  }

  console[method](LOG_PREFIX, event);
}

export const log = {
  error(event: string, details?: LogDetails) {
    writeLog("error", event, details);
  },
  info(event: string, details?: LogDetails) {
    // Info logs fire on hot paths (per playback tick); keep them out of
    // release builds where console calls are a real performance cost.
    if (!__DEV__) {
      return;
    }

    writeLog("log", event, details);
  },
  warn(event: string, details?: LogDetails) {
    writeLog("warn", event, details);
  },
};
