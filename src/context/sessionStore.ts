import AsyncStorage from "@react-native-async-storage/async-storage";
import * as SecureStore from "expo-secure-store";
import * as v from "valibot";

import { errorMessage, log } from "../logger";

const SESSION_STORAGE_KEY = "meercast.jellyfin.session";
const QUEUE_STORAGE_KEY = "meercast.jellyfin.queues";
export const SECURE_STORE_UNAVAILABLE_MESSAGE =
  "Secure session storage is not available on this device.";
export const PERSISTED_SESSION_SCHEMA_VERSION = 2;

export type JellyfinSessionUser = {
  Id: string;
  Name?: string | null;
};

export type JellyfinQueue = {
  lastActiveItemId?: string | null;
  lastActiveSeriesId?: string | null;
  lastActiveUpdatedAt?: string | null;
  lastCompletedItemId?: string | null;
  lastCompletedSeriesId?: string | null;
  recentCompletedItemIds?: string[] | null;
  recentCompletedSeriesIds?: string[] | null;
  updatedAt?: string | null;
};

export type PersistedJellyfinUserSession = {
  accessToken: string;
  user: JellyfinSessionUser;
};

export type PersistedJellyfinSessionStore = {
  activeUserId: string | null;
  schemaVersion: number;
  serverUrl: string;
  users: Record<string, PersistedJellyfinUserSession>;
};

export type PersistedQueueMap = Record<string, JellyfinQueue>;

export type SessionStoreLoadResult =
  | { status: "empty" }
  | { status: "invalid" }
  | { status: "ok"; store: PersistedJellyfinSessionStore };

export const EMPTY_QUEUE: JellyfinQueue = {
  lastActiveItemId: null,
  lastActiveSeriesId: null,
  lastActiveUpdatedAt: null,
  lastCompletedItemId: null,
  lastCompletedSeriesId: null,
  recentCompletedItemIds: null,
  recentCompletedSeriesIds: null,
  updatedAt: null,
};

function normalizeRecentCompletedSeriesIds(
  queue: JellyfinQueue,
): string[] | null {
  if (queue.recentCompletedSeriesIds) {
    return queue.recentCompletedSeriesIds;
  }

  // Seed the history from the legacy single-series field so existing users
  // start with a one-deep window instead of none after upgrading.
  return queue.lastCompletedSeriesId ? [queue.lastCompletedSeriesId] : null;
}

export function normalizeQueue(queue: JellyfinQueue): JellyfinQueue {
  return {
    lastActiveItemId: queue.lastActiveItemId ?? null,
    lastActiveSeriesId: queue.lastActiveSeriesId ?? null,
    lastActiveUpdatedAt: queue.lastActiveUpdatedAt ?? null,
    lastCompletedItemId: queue.lastCompletedItemId ?? null,
    lastCompletedSeriesId: queue.lastCompletedSeriesId ?? null,
    recentCompletedItemIds: queue.recentCompletedItemIds ?? null,
    recentCompletedSeriesIds: normalizeRecentCompletedSeriesIds(queue),
    updatedAt: queue.updatedAt ?? null,
  };
}

const NonEmptyStringSchema = v.pipe(v.string(), v.minLength(1));
const NullableStringSchema = v.optional(v.nullable(v.string()));

const JellyfinSessionUserSchema = v.object({
  Id: NonEmptyStringSchema,
  Name: NullableStringSchema,
});

const JellyfinQueueSchema = v.object({
  lastActiveItemId: NullableStringSchema,
  lastActiveSeriesId: NullableStringSchema,
  lastActiveUpdatedAt: NullableStringSchema,
  lastCompletedItemId: NullableStringSchema,
  lastCompletedSeriesId: NullableStringSchema,
  recentCompletedItemIds: v.optional(v.nullable(v.array(v.string()))),
  recentCompletedSeriesIds: v.optional(v.nullable(v.array(v.string()))),
  updatedAt: NullableStringSchema,
});

// `queue` only appears in schema version <= 1 payloads; migration 1 -> 2
// moves it to the queue store and strips it from the secure payload.
const PersistedJellyfinUserSessionSchema = v.object({
  accessToken: NonEmptyStringSchema,
  queue: v.optional(JellyfinQueueSchema),
  user: JellyfinSessionUserSchema,
});

const PersistedJellyfinSessionStorePayloadSchema = v.pipe(
  v.object({
    activeUserId: v.nullable(v.string()),
    schemaVersion: v.optional(v.number()),
    serverUrl: NonEmptyStringSchema,
    users: v.record(NonEmptyStringSchema, PersistedJellyfinUserSessionSchema),
  }),
  v.check(
    (store) =>
      Object.entries(store.users).every(
        ([userId, userSession]) => userSession.user.Id === userId,
      ),
    "Persisted user map key must match the user id.",
  ),
);
type PersistedJellyfinSessionStorePayload = v.InferOutput<
  typeof PersistedJellyfinSessionStorePayloadSchema
>;

const PersistedQueueStoreSchema = v.object({
  queues: v.record(NonEmptyStringSchema, JellyfinQueueSchema),
  serverUrl: NonEmptyStringSchema,
});

type MigrationResult = {
  fromVersion: number;
  migrated: boolean;
  store: PersistedJellyfinSessionStore;
};
type SessionStoreMigration = (
  store: PersistedJellyfinSessionStorePayload,
) => PersistedJellyfinSessionStorePayload;

function storeSchemaVersion(
  store: PersistedJellyfinSessionStorePayload,
): number | null {
  if (store.schemaVersion === undefined) {
    return 0;
  }

  if (
    !Number.isInteger(store.schemaVersion) ||
    store.schemaVersion < 0 ||
    store.schemaVersion > PERSISTED_SESSION_SCHEMA_VERSION
  ) {
    return null;
  }

  return store.schemaVersion;
}

const PERSISTED_SESSION_MIGRATIONS: Record<number, SessionStoreMigration> = {
  // 0 -> 1 dropped stale queue suggestions so they are recomputed after the
  // queue-ranking fix; the queues are reset rather than carried forward.
  0: (store) => ({
    ...store,
    schemaVersion: 1,
    users: Object.fromEntries(
      Object.entries(store.users).map(([userId, userSession]) => [
        userId,
        {
          ...userSession,
          queue: { ...EMPTY_QUEUE },
        },
      ]),
    ),
  }),
  // 1 -> 2 moves queue context out of the secure payload; `load()` seeds the
  // queue store from the version 1 payload before this strips it.
  1: (store) => ({
    ...store,
    schemaVersion: 2,
    users: Object.fromEntries(
      Object.entries(store.users).map(([userId, { accessToken, user }]) => [
        userId,
        { accessToken, user },
      ]),
    ),
  }),
};

function migrateSessionStore(
  store: PersistedJellyfinSessionStorePayload,
): MigrationResult | null {
  const fromVersion = storeSchemaVersion(store);

  if (fromVersion === null) {
    return null;
  }

  let currentVersion = fromVersion;
  let migrated = false;
  let migratedStore = store;

  while (currentVersion < PERSISTED_SESSION_SCHEMA_VERSION) {
    const migration = PERSISTED_SESSION_MIGRATIONS[currentVersion];

    if (!migration) {
      return null;
    }

    migratedStore = migration(migratedStore);

    const nextVersion = storeSchemaVersion(migratedStore);

    if (nextVersion === null || nextVersion <= currentVersion) {
      return null;
    }

    currentVersion = nextVersion;
    migrated = true;
  }

  return {
    fromVersion,
    migrated,
    store: migratedStore as PersistedJellyfinSessionStore,
  };
}

/**
 * Queue context carried by a schema version 1 payload, to seed the queue
 * store when migrating to version 2. Version 0 payloads intentionally seed
 * nothing: their queues are reset by the 0 -> 1 migration.
 */
function queueSeedFromPayload(
  payload: PersistedJellyfinSessionStorePayload,
): PersistedQueueMap | null {
  if (payload.schemaVersion !== 1) {
    return null;
  }

  const entries = Object.entries(payload.users)
    .filter(([, userSession]) => userSession.queue !== undefined)
    .map(([userId, userSession]) => [
      userId,
      normalizeQueue(userSession.queue ?? {}),
    ]);

  return entries.length > 0 ? Object.fromEntries(entries) : null;
}

export type SessionStorage = {
  /** Skip the first availability probe, e.g. when a session is injected. */
  assumeAvailable: () => void;
  /** Delete the persisted session store and all queue context. */
  clear: () => Promise<void>;
  /** Availability is probed once and cached only when positive. */
  isAvailable: () => Promise<boolean>;
  /** Load, validate, migrate, and re-persist a migrated store. */
  load: () => Promise<SessionStoreLoadResult>;
  /** Per-user queue context for the server; `{}` when absent or stale. */
  loadQueues: (serverUrl: string) => Promise<PersistedQueueMap>;
  /** Throw `SECURE_STORE_UNAVAILABLE_MESSAGE` when the store is unusable. */
  require: () => Promise<void>;
  /** Persist the store; rejects with the raw storage error. */
  save: (store: PersistedJellyfinSessionStore) => Promise<void>;
  /** Persist queue context; failures are logged, never thrown. */
  saveQueues: (serverUrl: string, queues: PersistedQueueMap) => Promise<void>;
};

export function createSessionStorage(): SessionStorage {
  let availability: boolean | null = null;
  let lastWrite: Promise<unknown> = Promise.resolve();

  /**
   * Serializes every mutating storage operation. Each caller still gets its
   * own result/rejection, but two read-modify-write cycles can never
   * interleave and clobber each other's writes.
   */
  function enqueueWrite<TResult>(
    operation: () => Promise<TResult>,
  ): Promise<TResult> {
    const run = lastWrite.then(operation, operation);

    lastWrite = run.catch(() => undefined);

    return run;
  }

  async function isAvailable(): Promise<boolean> {
    if (availability !== true) {
      availability = await SecureStore.isAvailableAsync();
    }

    return availability;
  }

  async function require(): Promise<void> {
    if (!(await isAvailable())) {
      throw new Error(SECURE_STORE_UNAVAILABLE_MESSAGE);
    }
  }

  async function save(store: PersistedJellyfinSessionStore): Promise<void> {
    await SecureStore.setItemAsync(SESSION_STORAGE_KEY, JSON.stringify(store));
  }

  async function saveQueues(
    serverUrl: string,
    queues: PersistedQueueMap,
  ): Promise<void> {
    try {
      await AsyncStorage.setItem(
        QUEUE_STORAGE_KEY,
        JSON.stringify({ queues, serverUrl }),
      );
    } catch (error) {
      // Queue context is a lightweight hint; losing a write must never
      // break authentication or playback.
      log.warn("session.queue_store_write_failed", {
        error: errorMessage(error),
      });
    }
  }

  async function loadQueues(serverUrl: string): Promise<PersistedQueueMap> {
    let storedQueues: string | null = null;

    try {
      storedQueues = await AsyncStorage.getItem(QUEUE_STORAGE_KEY);
    } catch (error) {
      log.warn("session.queue_store_read_failed", {
        error: errorMessage(error),
      });
      return {};
    }

    if (!storedQueues) {
      return {};
    }

    let parsedQueues: unknown;

    try {
      parsedQueues = JSON.parse(storedQueues);
    } catch {
      await AsyncStorage.removeItem(QUEUE_STORAGE_KEY);
      log.warn("session.queue_store_invalid_deleted");
      return {};
    }

    const validation = v.safeParse(PersistedQueueStoreSchema, parsedQueues);

    if (!validation.success) {
      await AsyncStorage.removeItem(QUEUE_STORAGE_KEY);
      log.warn("session.queue_store_invalid_deleted");
      return {};
    }

    if (validation.output.serverUrl !== serverUrl) {
      return {};
    }

    return Object.fromEntries(
      Object.entries(validation.output.queues).map(([userId, queue]) => [
        userId,
        normalizeQueue(queue),
      ]),
    );
  }

  async function load(): Promise<SessionStoreLoadResult> {
    const storedSession = await SecureStore.getItemAsync(SESSION_STORAGE_KEY);

    if (!storedSession) {
      return { status: "empty" };
    }

    let parsedSession: unknown;

    try {
      parsedSession = JSON.parse(storedSession);
    } catch {
      await SecureStore.deleteItemAsync(SESSION_STORAGE_KEY);
      log.warn("session.restore_invalid_json_deleted");
      return { status: "invalid" };
    }

    const validation = v.safeParse(
      PersistedJellyfinSessionStorePayloadSchema,
      parsedSession,
    );

    if (!validation.success) {
      await SecureStore.deleteItemAsync(SESSION_STORAGE_KEY);
      log.warn("session.restore_invalid_store_deleted");
      return { status: "invalid" };
    }

    const migration = migrateSessionStore(validation.output);

    if (!migration) {
      await SecureStore.deleteItemAsync(SESSION_STORAGE_KEY);
      log.warn("session.restore_invalid_store_deleted");
      return { status: "invalid" };
    }

    if (migration.migrated) {
      const queueSeed = queueSeedFromPayload(validation.output);

      if (queueSeed) {
        await saveQueues(migration.store.serverUrl, queueSeed);
      }

      await save(migration.store);
      log.info("session.store_migrated", {
        fromVersion: migration.fromVersion,
        savedUserCount: Object.keys(migration.store.users).length,
        toVersion: PERSISTED_SESSION_SCHEMA_VERSION,
      });
    }

    return { status: "ok", store: migration.store };
  }

  async function clear(): Promise<void> {
    await SecureStore.deleteItemAsync(SESSION_STORAGE_KEY);

    try {
      await AsyncStorage.removeItem(QUEUE_STORAGE_KEY);
    } catch (error) {
      log.warn("session.queue_store_clear_failed", {
        error: errorMessage(error),
      });
    }
  }

  return {
    assumeAvailable: () => {
      availability = true;
    },
    clear: () => enqueueWrite(clear),
    isAvailable,
    load: () => enqueueWrite(load),
    loadQueues,
    require,
    save: (store) => enqueueWrite(() => save(store)),
    saveQueues: (serverUrl, queues) =>
      enqueueWrite(() => saveQueues(serverUrl, queues)),
  };
}
