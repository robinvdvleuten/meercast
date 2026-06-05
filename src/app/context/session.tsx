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

import { createJellyfinApi, type JellyfinApi } from "../../jellyfin/client";

const SESSION_STORAGE_KEY = "meercast.jellyfin.session";
const SECURE_STORE_UNAVAILABLE_MESSAGE =
  "Secure session storage is not available on this device.";
const SESSION_RESTORE_ERROR_MESSAGE =
  "Unable to restore the saved Jellyfin session.";
const SESSION_SAVE_ERROR_MESSAGE =
  "Unable to securely store the Jellyfin session.";

export type JellyfinSessionUser = {
  Id: string;
  Name?: string | null;
};

export type JellyfinSession = {
  api: JellyfinApi;
  user: JellyfinSessionUser;
};

export type JellyfinQueue = {
  lastCompletedItemId?: string | null;
  lastCompletedSeriesId?: string | null;
  updatedAt?: string | null;
};

export type PersistedJellyfinSession = {
  accessToken: string;
  queue: JellyfinQueue;
  serverUrl: string;
  user: JellyfinSessionUser;
};

type SessionStatus = "loading" | "ready";

type SessionContextValue = {
  clearSession: () => Promise<void>;
  queue: JellyfinQueue;
  restoreError: string | null;
  session: JellyfinSession | null;
  setSession: (
    session: JellyfinSession,
    persistedSession: PersistedJellyfinSession,
  ) => Promise<void>;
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
  lastCompletedItemId: null,
  lastCompletedSeriesId: null,
  updatedAt: null,
};

function isJellyfinQueue(value: unknown): value is JellyfinQueue {
  if (!value || typeof value !== "object") {
    return false;
  }

  const candidate = value as Partial<JellyfinQueue>;

  return (
    (candidate.lastCompletedItemId === undefined ||
      candidate.lastCompletedItemId === null ||
      typeof candidate.lastCompletedItemId === "string") &&
    (candidate.lastCompletedSeriesId === undefined ||
      candidate.lastCompletedSeriesId === null ||
      typeof candidate.lastCompletedSeriesId === "string") &&
    (candidate.updatedAt === undefined ||
      candidate.updatedAt === null ||
      typeof candidate.updatedAt === "string")
  );
}

function isPersistedJellyfinSession(
  value: unknown,
): value is PersistedJellyfinSession {
  if (!value || typeof value !== "object") {
    return false;
  }

  const candidate = value as Partial<PersistedJellyfinSession>;
  const user = candidate.user;

  return (
    typeof candidate.accessToken === "string" &&
    candidate.accessToken.length > 0 &&
    isJellyfinQueue(candidate.queue) &&
    typeof candidate.serverUrl === "string" &&
    candidate.serverUrl.length > 0 &&
    Boolean(user) &&
    typeof user === "object" &&
    typeof user.Id === "string" &&
    user.Id.length > 0 &&
    (user.Name === undefined ||
      user.Name === null ||
      typeof user.Name === "string")
  );
}

function createSessionFromPersistedSession(
  persistedSession: PersistedJellyfinSession,
): JellyfinSession {
  const api = createJellyfinApi(persistedSession.serverUrl);

  api.accessToken = persistedSession.accessToken;

  return {
    api,
    user: persistedSession.user,
  };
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
  const [queue, setQueueState] = useState<JellyfinQueue>(initialQueue);
  const [status, setStatus] = useState<SessionStatus>(
    initialSession ? "ready" : initialStatus,
  );
  const [restoreError, setRestoreError] = useState<string | null>(null);
  const isSecureStoreAvailableRef = useRef(false);
  const persistedSessionRef = useRef<PersistedJellyfinSession | null>(null);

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
          setStatus("ready");
          return;
        }

        let parsedSession: unknown;

        try {
          parsedSession = JSON.parse(storedSession);
        } catch {
          await SecureStore.deleteItemAsync(SESSION_STORAGE_KEY);

          if (isCurrent) {
            setStatus("ready");
          }
          return;
        }

        if (!isPersistedJellyfinSession(parsedSession)) {
          await SecureStore.deleteItemAsync(SESSION_STORAGE_KEY);

          if (isCurrent) {
            setStatus("ready");
          }
          return;
        }

        persistedSessionRef.current = parsedSession;
        setQueueState(parsedSession.queue);
        setSessionState(createSessionFromPersistedSession(parsedSession));
        setStatus("ready");
      } catch {
        if (isCurrent) {
          setSessionState(null);
          setRestoreError(SESSION_RESTORE_ERROR_MESSAGE);
          setStatus("ready");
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
  }, [initialSession]);

  const setSession = useCallback(
    async (
      nextSession: JellyfinSession,
      persistedSession: PersistedJellyfinSession,
    ) => {
      if (!isSecureStoreAvailableRef.current) {
        const isAvailable = await isSecureStoreAvailable();

        isSecureStoreAvailableRef.current = isAvailable;

        if (!isAvailable) {
          setRestoreError(SECURE_STORE_UNAVAILABLE_MESSAGE);
          throw new Error(SECURE_STORE_UNAVAILABLE_MESSAGE);
        }
      }

      try {
        await SecureStore.setItemAsync(
          SESSION_STORAGE_KEY,
          JSON.stringify(persistedSession),
        );
      } catch {
        setRestoreError(SESSION_SAVE_ERROR_MESSAGE);
        throw new Error(SESSION_SAVE_ERROR_MESSAGE);
      }

      setRestoreError(null);
      persistedSessionRef.current = persistedSession;
      setQueueState(persistedSession.queue);
      setSessionState(nextSession);
    },
    [],
  );

  const clearSession = useCallback(async () => {
    setSessionState(null);
    persistedSessionRef.current = null;
    setQueueState(EMPTY_QUEUE);

    if (!isSecureStoreAvailableRef.current) {
      const isAvailable = await isSecureStoreAvailable();

      isSecureStoreAvailableRef.current = isAvailable;

      if (!isAvailable) {
        return;
      }
    }

    try {
      await SecureStore.deleteItemAsync(SESSION_STORAGE_KEY);
    } catch {
      setRestoreError(SESSION_RESTORE_ERROR_MESSAGE);
    }
  }, []);

  const updateQueue = useCallback(async (nextQueue: JellyfinQueue) => {
    const persistedSession = persistedSessionRef.current;

    if (!persistedSession) {
      return;
    }

    const nextPersistedSession = {
      ...persistedSession,
      queue: nextQueue,
    };

    await SecureStore.setItemAsync(
      SESSION_STORAGE_KEY,
      JSON.stringify(nextPersistedSession),
    );
    persistedSessionRef.current = nextPersistedSession;
    setQueueState(nextQueue);
  }, []);

  const value = useMemo(
    () => ({
      clearSession,
      queue,
      restoreError,
      session,
      setSession,
      status,
      updateQueue,
    }),
    [
      clearSession,
      queue,
      restoreError,
      session,
      setSession,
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
