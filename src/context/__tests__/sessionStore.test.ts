import { beforeEach, describe, expect, it, jest } from "@jest/globals";
import * as SecureStore from "expo-secure-store";

import {
  createSessionStorage,
  EMPTY_QUEUE,
  normalizeQueue,
  PERSISTED_SESSION_SCHEMA_VERSION,
  type PersistedJellyfinSessionStore,
  SECURE_STORE_UNAVAILABLE_MESSAGE,
} from "../sessionStore";

jest.mock("expo-secure-store", () => ({
  __esModule: true,
  deleteItemAsync: jest.fn(),
  getItemAsync: jest.fn(),
  isAvailableAsync: jest.fn(),
  setItemAsync: jest.fn(),
}));

const mockDeleteItemAsync = jest.mocked(SecureStore.deleteItemAsync);
const mockGetItemAsync = jest.mocked(SecureStore.getItemAsync);
const mockIsAvailableAsync = jest.mocked(SecureStore.isAvailableAsync);
const mockSetItemAsync = jest.mocked(SecureStore.setItemAsync);

jest.spyOn(console, "log").mockImplementation(() => undefined);
jest.spyOn(console, "warn").mockImplementation(() => undefined);

function persistedStore(
  overrides: Partial<PersistedJellyfinSessionStore> = {},
): PersistedJellyfinSessionStore {
  return {
    activeUserId: "user-1",
    schemaVersion: PERSISTED_SESSION_SCHEMA_VERSION,
    serverUrl: "http://jellyfin.local:8096",
    users: {
      "user-1": {
        accessToken: "stored-token",
        queue: { ...EMPTY_QUEUE },
        user: { Id: "user-1", Name: "Alex" },
      },
    },
    ...overrides,
  };
}

beforeEach(() => {
  jest.clearAllMocks();
  mockDeleteItemAsync.mockResolvedValue(undefined);
  mockGetItemAsync.mockResolvedValue(null);
  mockIsAvailableAsync.mockResolvedValue(true);
  mockSetItemAsync.mockResolvedValue(undefined);
});

describe("normalizeQueue", () => {
  it("fills missing fields with null", () => {
    expect(normalizeQueue({})).toEqual(EMPTY_QUEUE);
  });

  it("seeds recent series history from the legacy single-series field", () => {
    expect(normalizeQueue({ lastCompletedSeriesId: "series-1" })).toEqual({
      ...EMPTY_QUEUE,
      lastCompletedSeriesId: "series-1",
      recentCompletedSeriesIds: ["series-1"],
    });
  });

  it("keeps an existing recent series history", () => {
    expect(
      normalizeQueue({
        lastCompletedSeriesId: "series-1",
        recentCompletedSeriesIds: ["series-2"],
      }).recentCompletedSeriesIds,
    ).toEqual(["series-2"]);
  });
});

describe("createSessionStorage availability", () => {
  it("caches a positive availability probe", async () => {
    const storage = createSessionStorage();

    await expect(storage.isAvailable()).resolves.toBe(true);
    await expect(storage.isAvailable()).resolves.toBe(true);

    expect(mockIsAvailableAsync).toHaveBeenCalledTimes(1);
  });

  it("re-probes after a negative availability result", async () => {
    mockIsAvailableAsync.mockResolvedValueOnce(false);
    const storage = createSessionStorage();

    await expect(storage.isAvailable()).resolves.toBe(false);
    await expect(storage.isAvailable()).resolves.toBe(true);

    expect(mockIsAvailableAsync).toHaveBeenCalledTimes(2);
  });

  it("require rejects with the unavailable message", async () => {
    mockIsAvailableAsync.mockResolvedValue(false);
    const storage = createSessionStorage();

    await expect(storage.require()).rejects.toThrow(
      SECURE_STORE_UNAVAILABLE_MESSAGE,
    );
  });

  it("assumeAvailable skips the probe", async () => {
    const storage = createSessionStorage();

    storage.assumeAvailable();
    await expect(storage.isAvailable()).resolves.toBe(true);

    expect(mockIsAvailableAsync).not.toHaveBeenCalled();
  });
});

describe("createSessionStorage load", () => {
  it("returns empty when nothing is stored", async () => {
    await expect(createSessionStorage().load()).resolves.toEqual({
      status: "empty",
    });
  });

  it("deletes invalid JSON and reports invalid", async () => {
    mockGetItemAsync.mockResolvedValue("{not json");

    await expect(createSessionStorage().load()).resolves.toEqual({
      status: "invalid",
    });
    expect(mockDeleteItemAsync).toHaveBeenCalledWith(
      "meercast.jellyfin.session",
    );
  });

  it("deletes schema-invalid stores and reports invalid", async () => {
    mockGetItemAsync.mockResolvedValue(
      JSON.stringify({ serverUrl: "", users: {} }),
    );

    await expect(createSessionStorage().load()).resolves.toEqual({
      status: "invalid",
    });
    expect(mockDeleteItemAsync).toHaveBeenCalledWith(
      "meercast.jellyfin.session",
    );
  });

  it("returns a current-version store without re-persisting", async () => {
    const store = persistedStore();

    mockGetItemAsync.mockResolvedValue(JSON.stringify(store));

    await expect(createSessionStorage().load()).resolves.toEqual({
      status: "ok",
      store,
    });
    expect(mockSetItemAsync).not.toHaveBeenCalled();
  });

  it("migrates a legacy versionless store and persists the result", async () => {
    const legacyStore = {
      activeUserId: "user-1",
      serverUrl: "http://jellyfin.local:8096",
      users: {
        "user-1": {
          accessToken: "stored-token",
          queue: { lastCompletedSeriesId: "stale-series" },
          user: { Id: "user-1", Name: "Alex" },
        },
      },
    };

    mockGetItemAsync.mockResolvedValue(JSON.stringify(legacyStore));

    const result = await createSessionStorage().load();

    expect(result).toEqual({
      status: "ok",
      store: persistedStore({ schemaVersion: 1 }),
    });
    expect(mockSetItemAsync).toHaveBeenCalledTimes(1);

    const [storageKey, persistedPayload] = mockSetItemAsync.mock.calls[0];

    expect(storageKey).toBe("meercast.jellyfin.session");
    expect(JSON.parse(persistedPayload)).toEqual(
      persistedStore({ schemaVersion: 1 }),
    );
  });

  it("rejects stores claiming a future schema version", async () => {
    mockGetItemAsync.mockResolvedValue(
      JSON.stringify(
        persistedStore({
          schemaVersion: PERSISTED_SESSION_SCHEMA_VERSION + 1,
        }),
      ),
    );

    await expect(createSessionStorage().load()).resolves.toEqual({
      status: "invalid",
    });
    expect(mockDeleteItemAsync).toHaveBeenCalledWith(
      "meercast.jellyfin.session",
    );
  });
});

describe("createSessionStorage save and clear", () => {
  it("persists the serialized store", async () => {
    const store = persistedStore();

    await createSessionStorage().save(store);

    expect(mockSetItemAsync).toHaveBeenCalledWith(
      "meercast.jellyfin.session",
      JSON.stringify(store),
    );
  });

  it("clear deletes the persisted store", async () => {
    await createSessionStorage().clear();

    expect(mockDeleteItemAsync).toHaveBeenCalledWith(
      "meercast.jellyfin.session",
    );
  });
});
