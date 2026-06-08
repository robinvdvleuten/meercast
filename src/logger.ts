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

export function errorMessage(
  error: unknown,
  fallback = "Unknown error",
): string {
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
    writeLog("log", event, details);
  },
  warn(event: string, details?: LogDetails) {
    writeLog("warn", event, details);
  },
};
