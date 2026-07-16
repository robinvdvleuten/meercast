import { beforeEach, describe, expect, it, jest } from "@jest/globals";
import AsyncStorage from "@react-native-async-storage/async-storage";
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

jest.mock("@react-native-async-storage/async-storage", () => ({
  __esModule: true,
  default: {
    getItem: jest.fn(),
    removeItem: jest.fn(),
    setItem: jest.fn(),
  },
}));

const mockDeleteItemAsync = jest.mocked(SecureStore.deleteItemAsync);
const mockGetItemAsync = jest.mocked(SecureStore.getItemAsync);
const mockIsAvailableAsync = jest.mocked(SecureStore.isAvailableAsync);
const mockSetItemAsync = jest.mocked(SecureStore.setItemAsync);
const mockAsyncGetItem = jest.mocked(AsyncStorage.getItem);
const mockAsyncRemoveItem = jest.mocked(AsyncStorage.removeItem);
const mockAsyncSetItem = jest.mocked(AsyncStorage.setItem);

jest.spyOn(console, "log").mockImplementation(() => undefined);
jest.spyOn(console, "warn").mockImplementation(() => undefined);

const TEST_SERVER_URL = "http://jellyfin.local:8096";

function persistedStore(
  overrides: Partial<PersistedJellyfinSessionStore> = {},
): PersistedJellyfinSessionStore {
  return {
    activeUserId: "user-1",
    schemaVersion: PERSISTED_SESSION_SCHEMA_VERSION,
    serverUrl: TEST_SERVER_URL,
    users: {
      "user-1": {
        accessToken: "stored-token",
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
  mockAsyncGetItem.mockResolvedValue(null);
  mockAsyncRemoveItem.mockResolvedValue(undefined);
  mockAsyncSetItem.mockResolvedValue(undefined);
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

  it("keeps an existing recent item history and defaults it to null", () => {
    expect(normalizeQueue({}).recentCompletedItemIds).toBeNull();
    expect(
      normalizeQueue({
        recentCompletedItemIds: ["item-2", "item-1"],
      }).recentCompletedItemIds,
    ).toEqual(["item-2", "item-1"]);
  });

  it("does not seed recent item history from the legacy completed item", () => {
    // Unlike the series history, there is no legacy single-item window worth
    // seeding; a one-deep seed adds nothing to a 25-deep history.
    expect(
      normalizeQueue({ lastCompletedItemId: "item-1" }).recentCompletedItemIds,
    ).toBeNull();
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
    expect(mockAsyncSetItem).not.toHaveBeenCalled();
  });

  it("migrates a version 1 store and seeds the queue store", async () => {
    const versionOneStore = {
      activeUserId: "user-1",
      schemaVersion: 1,
      serverUrl: TEST_SERVER_URL,
      users: {
        "user-1": {
          accessToken: "stored-token",
          queue: { lastCompletedSeriesId: "show-previous" },
          user: { Id: "user-1", Name: "Alex" },
        },
      },
    };

    mockGetItemAsync.mockResolvedValue(JSON.stringify(versionOneStore));

    const result = await createSessionStorage().load();

    expect(result).toEqual({ status: "ok", store: persistedStore() });
    expect(mockSetItemAsync).toHaveBeenCalledTimes(1);

    const [storageKey, persistedPayload] = mockSetItemAsync.mock.calls[0];

    expect(storageKey).toBe("meercast.jellyfin.session");
    expect(JSON.parse(persistedPayload)).toEqual(persistedStore());

    expect(mockAsyncSetItem).toHaveBeenCalledTimes(1);

    const [queueKey, queuePayload] = mockAsyncSetItem.mock.calls[0];

    expect(queueKey).toBe("meercast.jellyfin.queues");
    expect(JSON.parse(queuePayload)).toEqual({
      queues: {
        "user-1": normalizeQueue({ lastCompletedSeriesId: "show-previous" }),
      },
      serverUrl: TEST_SERVER_URL,
    });
  });

  it("migrates a legacy versionless store without seeding queues", async () => {
    const legacyStore = {
      activeUserId: "user-1",
      serverUrl: TEST_SERVER_URL,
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

    expect(result).toEqual({ status: "ok", store: persistedStore() });
    expect(mockAsyncSetItem).not.toHaveBeenCalled();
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

describe("createSessionStorage queues", () => {
  it("returns an empty map when nothing is stored", async () => {
    await expect(
      createSessionStorage().loadQueues(TEST_SERVER_URL),
    ).resolves.toEqual({});
  });

  it("returns normalized queues for the matching server", async () => {
    mockAsyncGetItem.mockResolvedValue(
      JSON.stringify({
        queues: { "user-1": { lastCompletedSeriesId: "show-previous" } },
        serverUrl: TEST_SERVER_URL,
      }),
    );

    await expect(
      createSessionStorage().loadQueues(TEST_SERVER_URL),
    ).resolves.toEqual({
      "user-1": normalizeQueue({ lastCompletedSeriesId: "show-previous" }),
    });
  });

  it("round-trips a populated recent item history", async () => {
    mockAsyncGetItem.mockResolvedValue(
      JSON.stringify({
        queues: {
          "user-1": { recentCompletedItemIds: ["item-2", "item-1"] },
        },
        serverUrl: TEST_SERVER_URL,
      }),
    );

    const queues = await createSessionStorage().loadQueues(TEST_SERVER_URL);

    expect(queues["user-1"].recentCompletedItemIds).toEqual([
      "item-2",
      "item-1",
    ]);
  });

  it("ignores queues persisted for a different server", async () => {
    mockAsyncGetItem.mockResolvedValue(
      JSON.stringify({
        queues: { "user-1": { lastCompletedSeriesId: "show-previous" } },
        serverUrl: "http://other.local:8096",
      }),
    );

    await expect(
      createSessionStorage().loadQueues(TEST_SERVER_URL),
    ).resolves.toEqual({});
  });

  it("deletes an invalid queue store and returns an empty map", async () => {
    mockAsyncGetItem.mockResolvedValue("{not json");

    await expect(
      createSessionStorage().loadQueues(TEST_SERVER_URL),
    ).resolves.toEqual({});
    expect(mockAsyncRemoveItem).toHaveBeenCalledWith(
      "meercast.jellyfin.queues",
    );
  });

  it("persists queues under the queue storage key", async () => {
    await createSessionStorage().saveQueues(TEST_SERVER_URL, {
      "user-1": { ...EMPTY_QUEUE },
    });

    expect(mockAsyncSetItem).toHaveBeenCalledTimes(1);

    const [queueKey, queuePayload] = mockAsyncSetItem.mock.calls[0];

    expect(queueKey).toBe("meercast.jellyfin.queues");
    expect(JSON.parse(queuePayload)).toEqual({
      queues: { "user-1": { ...EMPTY_QUEUE } },
      serverUrl: TEST_SERVER_URL,
    });
  });

  it("swallows and logs queue write failures", async () => {
    mockAsyncSetItem.mockRejectedValue(new Error("disk full"));

    await expect(
      createSessionStorage().saveQueues(TEST_SERVER_URL, {}),
    ).resolves.toBeUndefined();
  });
});

describe("createSessionStorage write serialization", () => {
  it("queues a clear behind an in-flight save", async () => {
    let resolveSave: () => void = () => undefined;

    mockSetItemAsync.mockImplementationOnce(
      () =>
        new Promise((resolve) => {
          resolveSave = () => resolve(undefined);
        }),
    );

    const storage = createSessionStorage();
    const savePromise = storage.save(persistedStore());
    const clearPromise = storage.clear();

    await Promise.resolve();
    expect(mockSetItemAsync).toHaveBeenCalledTimes(1);
    expect(mockDeleteItemAsync).not.toHaveBeenCalled();

    resolveSave();
    await Promise.all([savePromise, clearPromise]);

    expect(mockDeleteItemAsync).toHaveBeenCalledWith(
      "meercast.jellyfin.session",
    );
  });

  it("keeps writing after a failed write", async () => {
    mockSetItemAsync.mockRejectedValueOnce(new Error("Keychain write failed"));

    const storage = createSessionStorage();

    await expect(storage.save(persistedStore())).rejects.toThrow(
      "Keychain write failed",
    );
    await expect(storage.save(persistedStore())).resolves.toBeUndefined();

    expect(mockSetItemAsync).toHaveBeenCalledTimes(2);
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

  it("clear deletes both the persisted store and queue context", async () => {
    await createSessionStorage().clear();

    expect(mockDeleteItemAsync).toHaveBeenCalledWith(
      "meercast.jellyfin.session",
    );
    expect(mockAsyncRemoveItem).toHaveBeenCalledWith(
      "meercast.jellyfin.queues",
    );
  });
});
