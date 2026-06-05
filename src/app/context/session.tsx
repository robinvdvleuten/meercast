import {
  createContext,
  type PropsWithChildren,
  useCallback,
  useContext,
  useMemo,
  useState,
} from "react";

import type { JellyfinApi } from "../../jellyfin/client";

export type JellyfinSessionUser = {
  Id: string;
  Name?: string | null;
};

export type JellyfinSession = {
  api: JellyfinApi;
  user: JellyfinSessionUser;
};

type SessionContextValue = {
  clearSession: () => void;
  session: JellyfinSession | null;
  setSession: (session: JellyfinSession) => void;
};

type SessionProviderProps = PropsWithChildren<{
  initialSession?: JellyfinSession | null;
}>;

const SessionContext = createContext<SessionContextValue | null>(null);

export function SessionProvider({
  children,
  initialSession = null,
}: SessionProviderProps) {
  const [session, setSessionState] = useState<JellyfinSession | null>(
    initialSession,
  );
  const clearSession = useCallback(() => {
    setSessionState(null);
  }, []);

  const value = useMemo(
    () => ({
      clearSession,
      session,
      setSession: setSessionState,
    }),
    [clearSession, session],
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
