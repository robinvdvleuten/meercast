import { afterEach, beforeEach, expect, it, jest } from "@jest/globals";

import { errorMessage, log, redactId } from "../logger";

let consoleErrorSpy: jest.SpiedFunction<typeof console.error>;
let consoleLogSpy: jest.SpiedFunction<typeof console.log>;
let consoleWarnSpy: jest.SpiedFunction<typeof console.warn>;

beforeEach(() => {
  consoleErrorSpy = jest
    .spyOn(console, "error")
    .mockImplementation(() => undefined);
  consoleLogSpy = jest
    .spyOn(console, "log")
    .mockImplementation(() => undefined);
  consoleWarnSpy = jest
    .spyOn(console, "warn")
    .mockImplementation(() => undefined);
});

afterEach(() => {
  consoleErrorSpy.mockRestore();
  consoleLogSpy.mockRestore();
  consoleWarnSpy.mockRestore();
});

it("writes info, warning, and error events to the expected console methods", () => {
  log.info("flow.started", { count: 2 });
  log.warn("flow.warning", { enabled: false });
  log.error("flow.failed", { error: "Network down" });

  expect(consoleLogSpy).toHaveBeenCalledWith("[meercast]", "flow.started", {
    count: 2,
  });
  expect(consoleWarnSpy).toHaveBeenCalledWith("[meercast]", "flow.warning", {
    enabled: false,
  });
  expect(consoleErrorSpy).toHaveBeenCalledWith("[meercast]", "flow.failed", {
    error: "Network down",
  });
});

it("redacts ids, URLs, tokens, and secrets from structured details", () => {
  log.info("auth.saved", {
    accessToken: "access-token",
    itemId: "item-123456789",
    nested: {
      playbackUrl: "https://jellyfin.example.test/videos/item-1/master.m3u8",
      secret: "quick-connect-secret",
      userId: "user-987654321",
    },
    serverUrl: "http://jellyfin.local:8096",
  });

  expect(consoleLogSpy).toHaveBeenCalledWith("[meercast]", "auth.saved", {
    accessToken: "[redacted]",
    itemId: "item...89",
    nested: {
      playbackUrl: "[redacted]",
      secret: "[redacted]",
      userId: "user...21",
    },
    serverUrl: "[redacted]",
  });
});

it("normalizes errors and short ids safely", () => {
  expect(errorMessage(new Error("Network down"))).toBe("Network down");
  expect(errorMessage("plain string")).toBe("plain string");
  expect(redactId("abc")).toBe("[redacted]");
  expect(redactId(null)).toBeNull();
});

it("uses the provided fallback for non-Error values", () => {
  expect(errorMessage(new Error("Boom"), "Custom fallback")).toBe("Boom");
  expect(errorMessage(undefined, "Custom fallback")).toBe("Custom fallback");
  expect(errorMessage("", "Custom fallback")).toBe("Custom fallback");
});

it("maps http response statuses to human-readable messages", () => {
  function httpError(status: number) {
    return Object.assign(new Error(`Request failed with status ${status}`), {
      response: { status },
    });
  }

  expect(errorMessage(httpError(401))).toBe(
    "The Jellyfin session is no longer valid. Sign in again.",
  );
  expect(errorMessage(httpError(403))).toBe(
    "The Jellyfin server refused this request.",
  );
  expect(errorMessage(httpError(404))).toBe(
    "The Jellyfin server could not find the requested item.",
  );
  expect(errorMessage(httpError(400))).toBe(
    "The Jellyfin server rejected the request (400).",
  );
  expect(errorMessage(httpError(503))).toBe(
    "The Jellyfin server returned an error (503).",
  );
});

it("falls through to the error message when the response has no status", () => {
  const error = Object.assign(new Error("Network Error"), { response: {} });

  expect(errorMessage(error)).toBe("Network Error");
});
