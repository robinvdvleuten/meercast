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

export type PersistedJellyfinSession = {
  accessToken: string;
  serverUrl: string;
  user: JellyfinSessionUser;
};

type SessionStatus = "loading" | "ready";

type SessionContextValue = {
  clearSession: () => Promise<void>;
  restoreError: string | null;
  session: JellyfinSession | null;
  setSession: (
    session: JellyfinSession,
    persistedSession: PersistedJellyfinSession,
  ) => Promise<void>;
  status: SessionStatus;
};

type SessionProviderProps = PropsWithChildren<{
  initialSession?: JellyfinSession | null;
  initialStatus?: SessionStatus;
}>;

const SessionContext = createContext<SessionContextValue | null>(null);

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
  initialSession = null,
  initialStatus = "loading",
}: SessionProviderProps) {
  const [session, setSessionState] = useState<JellyfinSession | null>(
    initialSession,
  );
  const [status, setStatus] = useState<SessionStatus>(
    initialSession ? "ready" : initialStatus,
  );
  const [restoreError, setRestoreError] = useState<string | null>(null);
  const isSecureStoreAvailableRef = useRef(false);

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
      setSessionState(nextSession);
    },
    [],
  );

  const clearSession = useCallback(async () => {
    setSessionState(null);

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

  const value = useMemo(
    () => ({
      clearSession,
      restoreError,
      session,
      setSession,
      status,
    }),
    [clearSession, restoreError, session, setSession, status],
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
