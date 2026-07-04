import * as SecureStore from "expo-secure-store";
import * as v from "valibot";

import { log } from "../logger";

const SESSION_STORAGE_KEY = "meercast.jellyfin.session";
export const SECURE_STORE_UNAVAILABLE_MESSAGE =
  "Secure session storage is not available on this device.";
export const PERSISTED_SESSION_SCHEMA_VERSION = 1;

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
  recentCompletedSeriesIds?: string[] | null;
  updatedAt?: string | null;
};

export type PersistedJellyfinUserSession = {
  accessToken: string;
  queue: JellyfinQueue;
  user: JellyfinSessionUser;
};

export type PersistedJellyfinSessionStore = {
  activeUserId: string | null;
  schemaVersion: number;
  serverUrl: string;
  users: Record<string, PersistedJellyfinUserSession>;
};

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
  recentCompletedSeriesIds: v.optional(v.nullable(v.array(v.string()))),
  updatedAt: NullableStringSchema,
});

const PersistedJellyfinUserSessionSchema = v.object({
  accessToken: NonEmptyStringSchema,
  queue: JellyfinQueueSchema,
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

type MigrationResult = {
  fromVersion: number;
  migrated: boolean;
  store: PersistedJellyfinSessionStore;
};
type SessionStoreMigration = (
  store: PersistedJellyfinSessionStorePayload,
) => PersistedJellyfinSessionStorePayload;

function emptyPersistedQueue(): JellyfinQueue {
  return { ...EMPTY_QUEUE };
}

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
  0: (store) => ({
    ...store,
    schemaVersion: 1,
    users: Object.fromEntries(
      Object.entries(store.users).map(([userId, userSession]) => [
        userId,
        {
          ...userSession,
          queue: emptyPersistedQueue(),
        },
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

export function parsePersistedSessionStore(
  parsedSession: unknown,
): MigrationResult | null {
  const validation = v.safeParse(
    PersistedJellyfinSessionStorePayloadSchema,
    parsedSession,
  );

  if (!validation.success) {
    return null;
  }

  return migrateSessionStore(validation.output);
}

export type SessionStorage = {
  /** Skip the first availability probe, e.g. when a session is injected. */
  assumeAvailable: () => void;
  /** Delete the persisted store. */
  clear: () => Promise<void>;
  /** Availability is probed once and cached only when positive. */
  isAvailable: () => Promise<boolean>;
  /** Load, validate, migrate, and re-persist a migrated store. */
  load: () => Promise<SessionStoreLoadResult>;
  /** Throw `SECURE_STORE_UNAVAILABLE_MESSAGE` when the store is unusable. */
  require: () => Promise<void>;
  /** Persist the store; rejects with the raw storage error. */
  save: (store: PersistedJellyfinSessionStore) => Promise<void>;
};

export function createSessionStorage(): SessionStorage {
  let availability: boolean | null = null;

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

    const migration = parsePersistedSessionStore(parsedSession);

    if (!migration) {
      await SecureStore.deleteItemAsync(SESSION_STORAGE_KEY);
      log.warn("session.restore_invalid_store_deleted");
      return { status: "invalid" };
    }

    if (migration.migrated) {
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
  }

  return {
    assumeAvailable: () => {
      availability = true;
    },
    clear,
    isAvailable,
    load,
    require,
    save,
  };
}
