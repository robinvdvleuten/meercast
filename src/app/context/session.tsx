import { createContext, type PropsWithChildren, useContext, useMemo, useState } from 'react';

import type { JellyfinApi } from '../../jellyfin/client';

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

const SessionContext = createContext<SessionContextValue | null>(null);

export function SessionProvider({ children }: PropsWithChildren) {
  const [session, setSessionState] = useState<JellyfinSession | null>(null);

  const value = useMemo(
    () => ({
      clearSession: () => {
        setSessionState(null);
      },
      session,
      setSession: setSessionState,
    }),
    [session],
  );

  return <SessionContext.Provider value={value}>{children}</SessionContext.Provider>;
}

export function useSession(): SessionContextValue {
  const value = useContext(SessionContext);

  if (!value) {
    throw new Error('useSession must be used within a SessionProvider.');
  }

  return value;
}
