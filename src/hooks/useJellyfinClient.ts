import { useMemo } from "react";

import { useSession } from "../context/session";
import { createClient, type JellyfinClient } from "../jellyfin/client";

export function useJellyfinClient(): JellyfinClient | null {
  const { session } = useSession();

  return useMemo(
    () => (session ? createClient(session.api, session.user.Id) : null),
    [session],
  );
}
