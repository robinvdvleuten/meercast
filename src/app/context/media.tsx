import {
  createContext,
  type PropsWithChildren,
  useCallback,
  useContext,
  useMemo,
  useState,
} from "react";

import type { PlaybackSource } from "../../jellyfin/client";

export type CurrentMedia = PlaybackSource;

type MediaContextValue = {
  clearCurrent: () => void;
  current: CurrentMedia | null;
  setCurrent: (media: CurrentMedia) => void;
};

type MediaProviderProps = PropsWithChildren<{
  initialCurrent?: CurrentMedia | null;
}>;

const MediaContext = createContext<MediaContextValue | null>(null);

export function MediaProvider({
  children,
  initialCurrent = null,
}: MediaProviderProps) {
  const [current, setCurrentState] = useState<CurrentMedia | null>(
    initialCurrent,
  );
  const clearCurrent = useCallback(() => {
    setCurrentState(null);
  }, []);

  const value = useMemo(
    () => ({
      clearCurrent,
      current,
      setCurrent: setCurrentState,
    }),
    [clearCurrent, current],
  );

  return (
    <MediaContext.Provider value={value}>{children}</MediaContext.Provider>
  );
}

export function useMedia(): MediaContextValue {
  const value = useContext(MediaContext);

  if (!value) {
    throw new Error("useMedia must be used within a MediaProvider.");
  }

  return value;
}
