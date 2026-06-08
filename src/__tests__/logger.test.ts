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
  expect(errorMessage("plain string")).toBe("Unknown error");
  expect(redactId("abc")).toBe("[redacted]");
  expect(redactId(null)).toBeNull();
});

it("uses the provided fallback for non-Error values", () => {
  expect(errorMessage(new Error("Boom"), "Custom fallback")).toBe("Boom");
  expect(errorMessage(undefined, "Custom fallback")).toBe("Custom fallback");
});
