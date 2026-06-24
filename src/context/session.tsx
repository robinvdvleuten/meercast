import {
  createContext,
  type PropsWithChildren,
  useCallback,
  useContext,
  useEffect,
  useMemo,
  useRef,
  useState,
} from "react";
import * as SecureStore from "expo-secure-store";
import * as v from "valibot";

import { createJellyfinApi, type JellyfinApi } from "../jellyfin/client";
import { getOrCreateJellyfinDeviceId } from "../jellyfin/deviceId";
import { errorMessage, log } from "../logger";

const SESSION_STORAGE_KEY = "meercast.jellyfin.session";
const SECURE_STORE_UNAVAILABLE_MESSAGE =
  "Secure session storage is not available on this device.";
const SESSION_RESTORE_ERROR_MESSAGE =
  "Unable to restore the saved Jellyfin session.";
const SESSION_SAVE_ERROR_MESSAGE =
  "Unable to securely store the Jellyfin session.";
export const PERSISTED_SESSION_SCHEMA_VERSION = 1;

export type JellyfinSessionUser = {
  Id: string;
  Name?: string | null;
};

export type JellyfinSession = {
  api: JellyfinApi;
  user: JellyfinSessionUser;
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

type SessionStatus = "loading" | "ready";

type SaveAuthenticatedSessionInput = {
  accessToken: string;
  serverUrl: string;
  user: JellyfinSessionUser;
};

type SavedUser = JellyfinSessionUser & {
  isSaved: true;
};

type SessionContextValue = {
  activateSavedUser: (userId: string) => Promise<void>;
  clearActiveSession: () => Promise<void>;
  clearAllSessions: () => Promise<void>;
  queue: JellyfinQueue;
  restoreError: string | null;
  savedServerUrl: string | null;
  savedUsers: SavedUser[];
  saveAuthenticatedSession: (
    session: SaveAuthenticatedSessionInput,
  ) => Promise<void>;
  session: JellyfinSession | null;
  status: SessionStatus;
  updateQueue: (queue: JellyfinQueue) => Promise<void>;
};

type SessionProviderProps = PropsWithChildren<{
  initialQueue?: JellyfinQueue;
  initialSession?: JellyfinSession | null;
  initialStatus?: SessionStatus;
}>;

const SessionContext = createContext<SessionContextValue | null>(null);
const EMPTY_QUEUE: JellyfinQueue = {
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

function normalizeQueue(queue: JellyfinQueue): JellyfinQueue {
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

function parsePersistedSessionStore(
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

function createSession(
  serverUrl: string,
  userSession: PersistedJellyfinUserSession,
  deviceId: string,
): JellyfinSession {
  const api = createJellyfinApi(serverUrl, deviceId);

  api.accessToken = userSession.accessToken;

  return {
    api,
    user: userSession.user,
  };
}

function getActiveUserSession(
  store: PersistedJellyfinSessionStore,
): PersistedJellyfinUserSession | null {
  return store.activeUserId ? (store.users[store.activeUserId] ?? null) : null;
}

async function isSecureStoreAvailable(): Promise<boolean> {
  return SecureStore.isAvailableAsync();
}

export function SessionProvider({
  children,
  initialQueue = EMPTY_QUEUE,
  initialSession = null,
  initialStatus = "loading",
}: SessionProviderProps) {
  const [session, setSessionState] = useState<JellyfinSession | null>(
    initialSession,
  );
  const [queue, setQueueState] = useState<JellyfinQueue>(
    normalizeQueue(initialQueue),
  );
  const [status, setStatus] = useState<SessionStatus>(
    initialSession ? "ready" : initialStatus,
  );
  const [restoreError, setRestoreError] = useState<string | null>(null);
  const [savedServerUrl, setSavedServerUrl] = useState<string | null>(null);
  const [savedUsers, setSavedUsers] = useState<SavedUser[]>([]);
  const isSecureStoreAvailableRef = useRef(false);
  const persistedStoreRef = useRef<PersistedJellyfinSessionStore | null>(null);

  const publishPersistedStore = useCallback(
    (store: PersistedJellyfinSessionStore | null) => {
      persistedStoreRef.current = store;
      setSavedServerUrl(store?.serverUrl ?? null);
      setSavedUsers(
        store
          ? Object.values(store.users).map((userSession) => ({
              ...userSession.user,
              isSaved: true,
            }))
          : [],
      );
    },
    [],
  );

  const writePersistedStore = useCallback(
    async (store: PersistedJellyfinSessionStore) => {
      try {
        await SecureStore.setItemAsync(
          SESSION_STORAGE_KEY,
          JSON.stringify(store),
        );
      } catch (error) {
        setRestoreError(SESSION_SAVE_ERROR_MESSAGE);
        log.error("session.store_write_failed", {
          error: errorMessage(error),
          savedUserCount: Object.keys(store.users).length,
        });
        throw new Error(SESSION_SAVE_ERROR_MESSAGE);
      }

      setRestoreError(null);
      publishPersistedStore(store);
    },
    [publishPersistedStore],
  );

  const requireSecureStore = useCallback(async () => {
    if (isSecureStoreAvailableRef.current) {
      return;
    }

    const isAvailable = await isSecureStoreAvailable();

    isSecureStoreAvailableRef.current = isAvailable;

    if (!isAvailable) {
      setRestoreError(SECURE_STORE_UNAVAILABLE_MESSAGE);
      throw new Error(SECURE_STORE_UNAVAILABLE_MESSAGE);
    }
  }, []);

  useEffect(() => {
    let isCurrent = true;

    async function restoreSession() {
      try {
        const isAvailable = await isSecureStoreAvailable();

        if (!isCurrent) {
          return;
        }

        isSecureStoreAvailableRef.current = isAvailable;

        if (!isAvailable) {
          log.warn("session.secure_store_unavailable");
          setRestoreError(SECURE_STORE_UNAVAILABLE_MESSAGE);
          setStatus("ready");
          return;
        }

        const storedSession =
          await SecureStore.getItemAsync(SESSION_STORAGE_KEY);

        if (!isCurrent) {
          return;
        }

        if (!storedSession) {
          log.info("session.restore_empty");
          setStatus("ready");
          return;
        }

        let parsedSession: unknown;

        try {
          parsedSession = JSON.parse(storedSession);
        } catch {
          await SecureStore.deleteItemAsync(SESSION_STORAGE_KEY);
          log.warn("session.restore_invalid_json_deleted");

          if (isCurrent) {
            setStatus("ready");
          }
          return;
        }

        const migration = parsePersistedSessionStore(parsedSession);

        if (!migration) {
          await SecureStore.deleteItemAsync(SESSION_STORAGE_KEY);
          log.warn("session.restore_invalid_store_deleted");

          if (isCurrent) {
            setStatus("ready");
          }
          return;
        }

        const { fromVersion, migrated, store } = migration;

        if (migrated) {
          await SecureStore.setItemAsync(
            SESSION_STORAGE_KEY,
            JSON.stringify(store),
          );
          log.info("session.store_migrated", {
            fromVersion,
            savedUserCount: Object.keys(store.users).length,
            toVersion: PERSISTED_SESSION_SCHEMA_VERSION,
          });
        }

        publishPersistedStore(store);

        const activeUserSession = getActiveUserSession(store);

        if (activeUserSession) {
          const deviceId = await getOrCreateJellyfinDeviceId();

          setQueueState(normalizeQueue(activeUserSession.queue));
          setSessionState(
            createSession(store.serverUrl, activeUserSession, deviceId),
          );
          log.info("session.restore_active_user", {
            savedUserCount: Object.keys(store.users).length,
            userId: activeUserSession.user.Id,
          });
        } else {
          log.info("session.restore_saved_users", {
            savedUserCount: Object.keys(store.users).length,
          });
        }

        setStatus("ready");
      } catch (error) {
        if (isCurrent) {
          setSessionState(null);
          setQueueState(EMPTY_QUEUE);
          publishPersistedStore(null);
          setRestoreError(SESSION_RESTORE_ERROR_MESSAGE);
          setStatus("ready");
          log.error("session.restore_failed", {
            error: errorMessage(error),
          });
        }
      }
    }

    if (initialSession) {
      isSecureStoreAvailableRef.current = true;
      return () => {
        isCurrent = false;
      };
    }

    void restoreSession();

    return () => {
      isCurrent = false;
    };
  }, [initialSession, publishPersistedStore]);

  const saveAuthenticatedSession = useCallback(
    async ({ accessToken, serverUrl, user }: SaveAuthenticatedSessionInput) => {
      await requireSecureStore();
      const deviceId = await getOrCreateJellyfinDeviceId();

      const existingStore = persistedStoreRef.current;
      const existingUsers =
        existingStore?.serverUrl === serverUrl ? existingStore.users : {};
      const nextUserSession: PersistedJellyfinUserSession = {
        accessToken,
        queue: normalizeQueue(existingUsers[user.Id]?.queue ?? EMPTY_QUEUE),
        user,
      };
      const nextStore: PersistedJellyfinSessionStore = {
        activeUserId: user.Id,
        schemaVersion: PERSISTED_SESSION_SCHEMA_VERSION,
        serverUrl,
        users: {
          ...existingUsers,
          [user.Id]: nextUserSession,
        },
      };

      await writePersistedStore(nextStore);
      setQueueState(nextUserSession.queue);
      setSessionState(createSession(serverUrl, nextUserSession, deviceId));
      log.info("session.saved_authenticated_user", {
        savedUserCount: Object.keys(nextStore.users).length,
        userId: user.Id,
      });
    },
    [requireSecureStore, writePersistedStore],
  );

  const activateSavedUser = useCallback(
    async (userId: string) => {
      await requireSecureStore();
      const deviceId = await getOrCreateJellyfinDeviceId();

      const store = persistedStoreRef.current;
      const userSession = store?.users[userId];

      if (!store || !userSession) {
        throw new Error("No saved Jellyfin session exists for this user.");
      }

      const nextStore = {
        ...store,
        activeUserId: userId,
      };

      await writePersistedStore(nextStore);
      setQueueState(normalizeQueue(userSession.queue));
      setSessionState(createSession(store.serverUrl, userSession, deviceId));
      log.info("session.activated_saved_user", {
        savedUserCount: Object.keys(nextStore.users).length,
        userId,
      });
    },
    [requireSecureStore, writePersistedStore],
  );

  const clearActiveSession = useCallback(async () => {
    setSessionState(null);
    setQueueState(EMPTY_QUEUE);

    const store = persistedStoreRef.current;

    if (!store) {
      log.info("session.clear_active_without_store");
      return;
    }

    if (!isSecureStoreAvailableRef.current) {
      const isAvailable = await isSecureStoreAvailable();

      isSecureStoreAvailableRef.current = isAvailable;

      if (!isAvailable) {
        setRestoreError(SECURE_STORE_UNAVAILABLE_MESSAGE);
        log.warn("session.clear_active_secure_store_unavailable");
        return;
      }
    }

    await writePersistedStore({
      ...store,
      activeUserId: null,
    });
    log.info("session.cleared_active", {
      savedUserCount: Object.keys(store.users).length,
    });
  }, [writePersistedStore]);

  const clearAllSessions = useCallback(async () => {
    setSessionState(null);
    setQueueState(EMPTY_QUEUE);
    publishPersistedStore(null);

    if (!isSecureStoreAvailableRef.current) {
      const isAvailable = await isSecureStoreAvailable();

      isSecureStoreAvailableRef.current = isAvailable;

      if (!isAvailable) {
        log.warn("session.clear_all_secure_store_unavailable");
        return;
      }
    }

    try {
      await SecureStore.deleteItemAsync(SESSION_STORAGE_KEY);
      log.info("session.cleared_all");
    } catch {
      setRestoreError(SESSION_RESTORE_ERROR_MESSAGE);
      log.error("session.clear_all_failed");
    }
  }, [publishPersistedStore]);

  const updateQueue = useCallback(
    async (nextQueue: JellyfinQueue) => {
      const store = persistedStoreRef.current;
      const activeUserId = store?.activeUserId;

      if (!store || !activeUserId || !store.users[activeUserId]) {
        log.warn("session.queue_update_without_active_user");
        return;
      }

      const normalizedQueue = normalizeQueue(nextQueue);
      const nextStore: PersistedJellyfinSessionStore = {
        ...store,
        users: {
          ...store.users,
          [activeUserId]: {
            ...store.users[activeUserId],
            queue: normalizedQueue,
          },
        },
      };

      await requireSecureStore();
      await writePersistedStore(nextStore);
      setQueueState(normalizedQueue);
      log.info("session.queue_updated", {
        lastActiveItemId: normalizedQueue.lastActiveItemId,
        lastActiveSeriesId: normalizedQueue.lastActiveSeriesId,
        lastCompletedItemId: normalizedQueue.lastCompletedItemId,
        lastCompletedSeriesId: normalizedQueue.lastCompletedSeriesId,
        recentCompletedSeriesIds: normalizedQueue.recentCompletedSeriesIds,
        userId: activeUserId,
      });
    },
    [requireSecureStore, writePersistedStore],
  );

  const value = useMemo(
    () => ({
      activateSavedUser,
      clearActiveSession,
      clearAllSessions,
      queue,
      restoreError,
      savedServerUrl,
      savedUsers,
      saveAuthenticatedSession,
      session,
      status,
      updateQueue,
    }),
    [
      activateSavedUser,
      clearActiveSession,
      clearAllSessions,
      queue,
      restoreError,
      savedServerUrl,
      savedUsers,
      saveAuthenticatedSession,
      session,
      status,
      updateQueue,
    ],
  );

  return (
    <SessionContext.Provider value={value}>{children}</SessionContext.Provider>
  );
}

export function useSession(): SessionContextValue {
  const value = useContext(SessionContext);

  if (!value) {
    throw new Error("useSession must be used within a SessionProvider.");
  }

  return value;
}
