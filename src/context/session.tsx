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

import { createJellyfinApi, type JellyfinApi } from "../jellyfin/client";
import { getOrCreateJellyfinDeviceId } from "../jellyfin/deviceId";
import { errorMessage, log } from "../logger";
import {
  createSessionStorage,
  EMPTY_QUEUE,
  type JellyfinQueue,
  type JellyfinSessionUser,
  normalizeQueue,
  PERSISTED_SESSION_SCHEMA_VERSION,
  type PersistedJellyfinSessionStore,
  type PersistedJellyfinUserSession,
  type PersistedQueueMap,
  SECURE_STORE_UNAVAILABLE_MESSAGE,
} from "./sessionStore";

export {
  PERSISTED_SESSION_SCHEMA_VERSION,
  type JellyfinQueue,
  type JellyfinSessionUser,
  type PersistedJellyfinSessionStore,
  type PersistedJellyfinUserSession,
} from "./sessionStore";

const SESSION_RESTORE_ERROR_MESSAGE =
  "Unable to restore the saved Jellyfin session.";
const SESSION_SAVE_ERROR_MESSAGE =
  "Unable to securely store the Jellyfin session.";

export type JellyfinSession = {
  api: JellyfinApi;
  user: JellyfinSessionUser;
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
  updateQueue: (
    update: (queue: JellyfinQueue) => JellyfinQueue,
  ) => Promise<void>;
};

type SessionProviderProps = PropsWithChildren<{
  initialQueue?: JellyfinQueue;
  initialSession?: JellyfinSession | null;
  initialStatus?: SessionStatus;
}>;

const SessionContext = createContext<SessionContextValue | null>(null);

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

export function SessionProvider({
  children,
  initialQueue = EMPTY_QUEUE,
  initialSession = null,
  initialStatus = "loading",
}: SessionProviderProps) {
  const [storage] = useState(createSessionStorage);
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
  const persistedStoreRef = useRef<PersistedJellyfinSessionStore | null>(null);
  const persistedQueuesRef = useRef<PersistedQueueMap>({});

  const publishPersistedStore = useCallback(
    (store: PersistedJellyfinSessionStore | null) => {
      persistedStoreRef.current = store;
      setSavedServerUrl(store?.serverUrl ?? null);
      setSavedUsers((previousUsers) => {
        const nextUsers: SavedUser[] = store
          ? Object.values(store.users).map((userSession) => ({
              ...userSession.user,
              isSaved: true,
            }))
          : [];
        const isUnchanged =
          previousUsers.length === nextUsers.length &&
          previousUsers.every(
            (previousUser, index) =>
              previousUser.Id === nextUsers[index].Id &&
              previousUser.Name === nextUsers[index].Name,
          );

        return isUnchanged ? previousUsers : nextUsers;
      });
    },
    [],
  );

  const writePersistedStore = useCallback(
    async (store: PersistedJellyfinSessionStore) => {
      try {
        await storage.save(store);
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
    [publishPersistedStore, storage],
  );

  const requireSecureStore = useCallback(async () => {
    try {
      await storage.require();
    } catch (error) {
      setRestoreError(SECURE_STORE_UNAVAILABLE_MESSAGE);
      throw error;
    }
  }, [storage]);

  useEffect(() => {
    let isCurrent = true;

    async function restoreSession() {
      try {
        const isAvailable = await storage.isAvailable();

        if (!isCurrent) {
          return;
        }

        if (!isAvailable) {
          log.warn("session.secure_store_unavailable");
          setRestoreError(SECURE_STORE_UNAVAILABLE_MESSAGE);
          setStatus("ready");
          return;
        }

        const loadResult = await storage.load();

        if (!isCurrent) {
          return;
        }

        if (loadResult.status === "empty") {
          log.info("session.restore_empty");
          setStatus("ready");
          return;
        }

        if (loadResult.status === "invalid") {
          setStatus("ready");
          return;
        }

        const { store } = loadResult;
        const queues = await storage.loadQueues(store.serverUrl);

        if (!isCurrent) {
          return;
        }

        persistedQueuesRef.current = queues;
        publishPersistedStore(store);

        const activeUserSession = getActiveUserSession(store);

        if (activeUserSession) {
          const deviceId = await getOrCreateJellyfinDeviceId();

          setQueueState(
            normalizeQueue(queues[activeUserSession.user.Id] ?? EMPTY_QUEUE),
          );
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
          persistedQueuesRef.current = {};
          setRestoreError(SESSION_RESTORE_ERROR_MESSAGE);
          setStatus("ready");
          log.error("session.restore_failed", {
            error: errorMessage(error),
          });
        }
      }
    }

    if (initialSession) {
      storage.assumeAvailable();
      return () => {
        isCurrent = false;
      };
    }

    void restoreSession();

    return () => {
      isCurrent = false;
    };
  }, [initialSession, publishPersistedStore, storage]);

  const saveAuthenticatedSession = useCallback(
    async ({ accessToken, serverUrl, user }: SaveAuthenticatedSessionInput) => {
      await requireSecureStore();
      const deviceId = await getOrCreateJellyfinDeviceId();

      const existingStore = persistedStoreRef.current;
      const isSameServer = existingStore?.serverUrl === serverUrl;
      const existingUsers = isSameServer ? existingStore.users : {};

      if (!isSameServer) {
        persistedQueuesRef.current = {};
      }

      const nextUserSession: PersistedJellyfinUserSession = {
        accessToken,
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
      const nextQueue = normalizeQueue(
        persistedQueuesRef.current[user.Id] ?? EMPTY_QUEUE,
      );

      await writePersistedStore(nextStore);
      setQueueState(nextQueue);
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
      setQueueState(
        normalizeQueue(persistedQueuesRef.current[userId] ?? EMPTY_QUEUE),
      );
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

    if (!(await storage.isAvailable())) {
      setRestoreError(SECURE_STORE_UNAVAILABLE_MESSAGE);
      log.warn("session.clear_active_secure_store_unavailable");
      return;
    }

    try {
      await writePersistedStore({
        ...store,
        activeUserId: null,
      });
    } catch {
      // writePersistedStore already surfaced and logged the failure; the
      // clear helpers must never reject so callers can fire and forget.
      return;
    }

    log.info("session.cleared_active", {
      savedUserCount: Object.keys(store.users).length,
    });
  }, [storage, writePersistedStore]);

  const clearAllSessions = useCallback(async () => {
    setSessionState(null);
    setQueueState(EMPTY_QUEUE);
    publishPersistedStore(null);
    persistedQueuesRef.current = {};

    if (!(await storage.isAvailable())) {
      log.warn("session.clear_all_secure_store_unavailable");
      return;
    }

    try {
      await storage.clear();
      log.info("session.cleared_all");
    } catch {
      setRestoreError(SESSION_RESTORE_ERROR_MESSAGE);
      log.error("session.clear_all_failed");
    }
  }, [publishPersistedStore, storage]);

  const updateQueue = useCallback(
    async (update: (queue: JellyfinQueue) => JellyfinQueue) => {
      const store = persistedStoreRef.current;
      const activeUserId = store?.activeUserId;

      if (!store || !activeUserId || !store.users[activeUserId]) {
        log.warn("session.queue_update_without_active_user");
        return;
      }

      // The updater runs against the persisted queue, not a render-time
      // snapshot, so concurrent writers can never clobber each other.
      const normalizedQueue = normalizeQueue(
        update(
          normalizeQueue(
            persistedQueuesRef.current[activeUserId] ?? EMPTY_QUEUE,
          ),
        ),
      );

      persistedQueuesRef.current = {
        ...persistedQueuesRef.current,
        [activeUserId]: normalizedQueue,
      };
      setQueueState(normalizedQueue);
      await storage.saveQueues(store.serverUrl, persistedQueuesRef.current);
      log.info("session.queue_updated", {
        lastActiveItemId: normalizedQueue.lastActiveItemId,
        lastActiveSeriesId: normalizedQueue.lastActiveSeriesId,
        lastCompletedItemId: normalizedQueue.lastCompletedItemId,
        lastCompletedSeriesId: normalizedQueue.lastCompletedSeriesId,
        // The item history is 25 deep; log its size, not the ids.
        recentCompletedItemIdCount:
          normalizedQueue.recentCompletedItemIds?.length ?? 0,
        recentCompletedSeriesIds: normalizedQueue.recentCompletedSeriesIds,
        userId: activeUserId,
      });
    },
    [storage],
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
