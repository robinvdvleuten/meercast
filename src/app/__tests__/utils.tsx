import { jest } from "@jest/globals";
import { act, render } from "@testing-library/react-native";
import AsyncStorage from "@react-native-async-storage/async-storage";
import * as SecureStore from "expo-secure-store";
import { type ReactElement, type ReactNode, useEffect } from "react";
import { Text } from "react-native";

import {
  MediaProvider,
  type CurrentMedia,
  useMedia,
} from "../../context/media";
import {
  type JellyfinQueue,
  type JellyfinSessionUser,
  PERSISTED_SESSION_SCHEMA_VERSION,
  type PersistedJellyfinSessionStore,
  type PersistedJellyfinUserSession,
  SessionProvider,
  useSession,
} from "../../context/session";
import {
  type JellyfinApi,
  type JellyfinClient,
  authenticateQuickConnect,
  clearAccessToken,
  createClient,
  createJellyfinApi,
  getPublicUsers,
  getServerInfo,
  pollQuickConnect,
  revokeAccessToken,
  startQuickConnect,
} from "../../jellyfin/client";
import { getOrCreateJellyfinDeviceId } from "../../jellyfin/deviceId";

type MockVideoEventPayloads = {
  isExternalPlaybackActiveChange: {
    isExternalPlaybackActive: boolean;
    oldIsExternalPlaybackActive?: boolean;
  };
  playingChange: { isPlaying: boolean };
  playToEnd: undefined;
  statusChange: {
    error?: { message: string };
    oldStatus?: "error" | "idle" | "loading" | "readyToPlay";
    status: "error" | "idle" | "loading" | "readyToPlay";
  };
  timeUpdate: { currentTime: number };
};

type MockVideoEventName = keyof MockVideoEventPayloads;
type MockVideoEventListener<TEventName extends MockVideoEventName> = (
  payload: MockVideoEventPayloads[TEventName],
) => void;

export const mockVideoPlay = jest.fn();
export const mockVideoReplaceAsync = jest.fn<
  (source: unknown) => Promise<void>
>(async (source) => {
  mockVideoPlayer.status = source ? "readyToPlay" : "idle";
});
export const mockVideoPlayerSetup = jest.fn();
export const mockVideoSetCurrentTime = jest.fn<(value: number) => void>(
  (value) => {
    mockVideoCurrentTime = value;
  },
);
export const mockConsoleError = jest
  .spyOn(console, "error")
  .mockImplementation(() => undefined);
export const mockConsoleLog = jest
  .spyOn(console, "log")
  .mockImplementation(() => undefined);
export const mockConsoleWarn = jest
  .spyOn(console, "warn")
  .mockImplementation(() => undefined);
let mockVideoCurrentTime = 0;
export const mockVideoPlayer = {
  allowsExternalPlayback: false,
  get currentTime() {
    return mockVideoCurrentTime;
  },
  set currentTime(value: number) {
    mockVideoSetCurrentTime(value);
  },
  duration: 100,
  isExternalPlaybackActive: false,
  play: mockVideoPlay,
  replaceAsync: mockVideoReplaceAsync,
  staysActiveInBackground: false,
  status: "idle" as "error" | "idle" | "loading" | "readyToPlay",
  timeUpdateEventInterval: 0,
};
let mockVideoPlayerInitialized = false;
export const mockRouter = {
  push: jest.fn(),
  replace: jest.fn(),
};
const mockVideoEventListeners: {
  [TEventName in MockVideoEventName]: MockVideoEventListener<TEventName>[];
} = {
  isExternalPlaybackActiveChange: [],
  playingChange: [],
  playToEnd: [],
  statusChange: [],
  timeUpdate: [],
};
const mockVideoView = ({
  accessibilityLabel,
  fullscreenOptions,
}: {
  accessibilityLabel?: string;
  fullscreenOptions?: unknown;
}) => (
  <Text accessibilityLabel={accessibilityLabel}>
    {fullscreenOptions ? "Video player fullscreen" : "Video player"}
  </Text>
);

const mockActiveKeepAwakeTags = new Set<string>();

function useMockKeepAwake(tag?: string) {
  const keepAwakeTag = tag ?? "ExpoKeepAwakeDefaultTag";

  useEffect(() => {
    mockActiveKeepAwakeTags.add(keepAwakeTag);

    return () => {
      mockActiveKeepAwakeTags.delete(keepAwakeTag);
    };
  }, [keepAwakeTag]);
}

export const mockUseKeepAwake = jest.fn(useMockKeepAwake);

export function isKeepAwakeActive(tag: string) {
  return mockActiveKeepAwakeTags.has(tag);
}

jest.mock("expo-router", () => ({
  useRouter: () => mockRouter,
  Redirect: ({ href }: { href: string }) => {
    mockRouter.replace(href);

    return null;
  },
}));

jest.mock("expo-secure-store", () => ({
  __esModule: true,
  deleteItemAsync: jest.fn(),
  getItemAsync: jest.fn(),
  isAvailableAsync: jest.fn(),
  setItemAsync: jest.fn(),
}));

jest.mock("@react-native-async-storage/async-storage", () => ({
  __esModule: true,
  default: {
    getItem: jest.fn(),
    removeItem: jest.fn(),
    setItem: jest.fn(),
  },
}));

jest.mock("expo-keep-awake", () => ({
  __esModule: true,
  useKeepAwake: mockUseKeepAwake,
}));

jest.mock("react-native-safe-area-context", () => ({
  __esModule: true,
  SafeAreaProvider: ({ children }: { children: ReactNode }) => children,
  SafeAreaView: ({ children }: { children: ReactNode }) => children,
  useSafeAreaInsets: () => ({ top: 0, right: 0, bottom: 0, left: 0 }),
}));

jest.mock("expo", () => ({
  useEventListener: jest.fn(
    <TEventName extends MockVideoEventName>(
      _eventEmitter: unknown,
      eventName: TEventName,
      listener: MockVideoEventListener<TEventName>,
    ) => {
      mockVideoEventListeners[eventName].push(listener);
    },
  ),
}));

jest.mock("expo-video", () => ({
  useVideoPlayer: jest.fn(
    (
      _source: unknown,
      setup?: (player: {
        allowsExternalPlayback: boolean;
        currentTime: number;
        duration: number;
        isExternalPlaybackActive: boolean;
        play: () => void;
        replaceAsync: (source: unknown) => Promise<void>;
        staysActiveInBackground: boolean;
        status: "error" | "idle" | "loading" | "readyToPlay";
        timeUpdateEventInterval: number;
      }) => void,
    ) => {
      if (!mockVideoPlayerInitialized) {
        mockVideoPlayerInitialized = true;
        mockVideoPlayer.timeUpdateEventInterval = 0;
        setup?.(mockVideoPlayer);
        mockVideoPlayerSetup();
      }

      return mockVideoPlayer;
    },
  ),
  VideoView: mockVideoView,
}));

jest.mock("../../jellyfin/client", () => ({
  authenticateQuickConnect: jest.fn(),
  clearAccessToken: jest.fn(),
  revokeAccessToken: jest.fn(),
  createClient: jest.fn(),
  createJellyfinApi: jest.fn(),
  getPublicUsers: jest.fn(),
  getServerInfo: jest.fn(),
  pollQuickConnect: jest.fn(),
  startQuickConnect: jest.fn(),
}));

jest.mock("../../jellyfin/deviceId", () => ({
  getOrCreateJellyfinDeviceId: jest.fn(),
}));

export const api = { accessToken: "" } as unknown as JellyfinApi;

export const getMeercastStartupMediaMock =
  jest.fn<JellyfinClient["getStartupMedia"]>();
export const getRankedCurrentMediaMock =
  jest.fn<JellyfinClient["getRankedCurrentMedia"]>();
export const getPlaybackSourceMock =
  jest.fn<JellyfinClient["getPlaybackSource"]>();
export const getRankedNextMediaMock =
  jest.fn<JellyfinClient["getRankedNextMedia"]>();
export const reportPlaybackProgressMock =
  jest.fn<JellyfinClient["reportPlaybackProgress"]>();
export const reportPlaybackStartedMock =
  jest.fn<JellyfinClient["reportPlaybackStarted"]>();
export const reportPlaybackStoppedMock =
  jest.fn<JellyfinClient["reportPlaybackStopped"]>();

export const clientMock = {
  getStartupMedia: getMeercastStartupMediaMock,
  getRankedQueue: jest.fn<JellyfinClient["getRankedQueue"]>(),
  getRankedCurrentMedia: getRankedCurrentMediaMock,
  getRankedCurrentPlaybackSource:
    jest.fn<JellyfinClient["getRankedCurrentPlaybackSource"]>(),
  getRankedNextMedia: getRankedNextMediaMock,
  getRankedNextPlaybackSource:
    jest.fn<JellyfinClient["getRankedNextPlaybackSource"]>(),
  getPlaybackSource: getPlaybackSourceMock,
  reportPlaybackStarted: reportPlaybackStartedMock,
  reportPlaybackProgress: reportPlaybackProgressMock,
  reportPlaybackStopped: reportPlaybackStoppedMock,
} satisfies JellyfinClient;

export const createJellyfinApiMock = jest.mocked(createJellyfinApi);
export const createClientMock = jest.mocked(createClient);
export const getServerInfoMock = jest.mocked(getServerInfo);
export const getPublicUsersMock = jest.mocked(getPublicUsers);
export const startQuickConnectMock = jest.mocked(startQuickConnect);
export const pollQuickConnectMock = jest.mocked(pollQuickConnect);
export const authenticateQuickConnectMock = jest.mocked(
  authenticateQuickConnect,
);
export const clearAccessTokenMock = jest.mocked(clearAccessToken);
export const revokeAccessTokenMock = jest.mocked(revokeAccessToken);
export const getOrCreateJellyfinDeviceIdMock = jest.mocked(
  getOrCreateJellyfinDeviceId,
);
export const mockSecureStoreDeleteItemAsync = jest.mocked(
  SecureStore.deleteItemAsync,
);
export const mockSecureStoreGetItemAsync = jest.mocked(
  SecureStore.getItemAsync,
);
export const mockSecureStoreIsAvailableAsync = jest.mocked(
  SecureStore.isAvailableAsync,
);
export const mockSecureStoreSetItemAsync = jest.mocked(
  SecureStore.setItemAsync,
);
export const mockAsyncStorageGetItem = jest.mocked(AsyncStorage.getItem);
export const mockAsyncStorageRemoveItem = jest.mocked(AsyncStorage.removeItem);
export const mockAsyncStorageSetItem = jest.mocked(AsyncStorage.setItem);

export const defaultMedia: CurrentMedia = {
  backdropUri:
    "https://jellyfin.example.test/Items/show-1/Images/Backdrop?tag=show-backdrop",
  itemId: "item-1",
  resumePositionSeconds: 0,
  runtimeLabel: "23 min",
  seriesId: "show-1",
  seriesName: "Babar",
  thumbnailUri:
    "https://jellyfin.example.test/Items/item-1/Images/Primary?tag=primary",
  title: "Tagged Feature",
};

export const nextMedia: CurrentMedia = {
  backdropUri:
    "https://jellyfin.example.test/Items/show-1/Images/Backdrop?tag=next-backdrop",
  itemId: "item-2",
  resumePositionSeconds: 0,
  runtimeLabel: "24 min",
  seriesId: "show-2",
  seriesName: "Babar",
  thumbnailUri:
    "https://jellyfin.example.test/Items/item-2/Images/Primary?tag=next-primary",
  title: "Next Feature",
};

export const defaultPlaybackSource = {
  ...defaultMedia,
  audioTracks: [],
  contentType: "hls" as const,
  mediaSourceId: "media-source-1",
  playMethod: "Transcode" as const,
  playSessionId: "play-session-1",
  subtitleTracks: [],
  uri: "https://jellyfin.example.test/videos/item-1/master.m3u8",
};

export const TEST_SERVER_URL = "http://jellyfin.local:8096";
export const TEST_QUEUE_TIMESTAMP = "2026-06-05T12:00:00.000Z";

type PersistedUserSessionOverrides = {
  accessToken?: string;
  user?: JellyfinSessionUser;
};

type LegacyPersistedUserSessionOverrides = PersistedUserSessionOverrides & {
  queue?: JellyfinQueue;
};

type PersistedSessionStoreOverrides = {
  activeUserId?: string | null;
  serverUrl?: string;
  schemaVersion?: number;
  users?: Record<string, PersistedJellyfinUserSession>;
};

const NULL_QUEUE: Required<JellyfinQueue> = {
  lastActiveItemId: null,
  lastActiveSeriesId: null,
  lastActiveUpdatedAt: null,
  lastCompletedItemId: null,
  lastCompletedSeriesId: null,
  recentCompletedItemIds: null,
  recentCompletedSeriesIds: null,
  updatedAt: null,
};

export function persistedQueue(overrides: JellyfinQueue = {}): JellyfinQueue {
  return {
    ...NULL_QUEUE,
    ...overrides,
  };
}

export function persistedUserSession({
  accessToken = "stored-token",
  user = { Id: "user-1", Name: "Alex" },
}: PersistedUserSessionOverrides = {}): PersistedJellyfinUserSession {
  return {
    accessToken,
    user,
  };
}

export function legacyPersistedUserSession({
  accessToken = "stored-token",
  queue,
  user = { Id: "user-1", Name: "Alex" },
}: LegacyPersistedUserSessionOverrides = {}): PersistedJellyfinUserSession & {
  queue: JellyfinQueue;
} {
  return {
    accessToken,
    queue: persistedQueue(queue),
    user,
  };
}

export function storedQueueStore(
  queues: Record<string, JellyfinQueue>,
  serverUrl: string = TEST_SERVER_URL,
): string {
  return JSON.stringify({
    queues: Object.fromEntries(
      Object.entries(queues).map(([userId, queue]) => [
        userId,
        persistedQueue(queue),
      ]),
    ),
    serverUrl,
  });
}

export function persistedSessionStore({
  activeUserId = "user-1",
  schemaVersion = PERSISTED_SESSION_SCHEMA_VERSION,
  serverUrl = TEST_SERVER_URL,
  users,
}: PersistedSessionStoreOverrides = {}): PersistedJellyfinSessionStore {
  const defaultUserSession = persistedUserSession();

  return {
    activeUserId,
    schemaVersion,
    serverUrl,
    users: users ?? {
      [defaultUserSession.user.Id]: defaultUserSession,
    },
  };
}

export function storedPersistedSession(
  overrides: PersistedSessionStoreOverrides = {},
): string {
  return JSON.stringify(persistedSessionStore(overrides));
}

export function storedLegacyPersistedSession({
  activeUserId = "user-1",
  serverUrl = TEST_SERVER_URL,
  users,
}: {
  activeUserId?: string | null;
  serverUrl?: string;
  users?: Record<string, PersistedJellyfinUserSession>;
} = {}): string {
  const defaultUserSession = legacyPersistedUserSession();

  return JSON.stringify({
    activeUserId,
    serverUrl,
    users: users ?? {
      [defaultUserSession.user.Id]: defaultUserSession,
    },
  });
}

export const nextPlaybackSource = {
  ...nextMedia,
  audioTracks: [],
  contentType: "hls" as const,
  mediaSourceId: "media-source-2",
  playMethod: "Transcode" as const,
  playSessionId: "play-session-2",
  subtitleTracks: [],
  uri: "https://jellyfin.example.test/videos/item-2/master.m3u8",
};

export function resetAppRouteMocks() {
  jest.clearAllMocks();
  api.accessToken = "";
  mockVideoPlay.mockClear();
  mockVideoSetCurrentTime.mockClear();
  mockVideoReplaceAsync.mockClear();
  mockVideoReplaceAsync.mockImplementation(async (source) => {
    mockVideoPlayer.status = source ? "readyToPlay" : "idle";
  });
  mockVideoPlayerSetup.mockClear();
  mockVideoPlayerInitialized = false;
  mockVideoPlayer.allowsExternalPlayback = false;
  mockVideoCurrentTime = 0;
  mockVideoPlayer.duration = 100;
  mockVideoPlayer.isExternalPlaybackActive = false;
  mockVideoPlayer.staysActiveInBackground = false;
  mockVideoPlayer.status = "idle";
  mockVideoPlayer.timeUpdateEventInterval = 0;
  mockVideoEventListeners.isExternalPlaybackActiveChange = [];
  mockVideoEventListeners.playingChange = [];
  mockVideoEventListeners.playToEnd = [];
  mockVideoEventListeners.statusChange = [];
  mockVideoEventListeners.timeUpdate = [];
  mockActiveKeepAwakeTags.clear();

  createJellyfinApiMock.mockReturnValue(api);
  createClientMock.mockReturnValue(clientMock);
  getOrCreateJellyfinDeviceIdMock.mockResolvedValue("test-device-id");
  getMeercastStartupMediaMock.mockResolvedValue(defaultMedia);
  getRankedCurrentMediaMock.mockResolvedValue(defaultMedia);
  getRankedNextMediaMock.mockResolvedValue(nextMedia);
  getPlaybackSourceMock.mockImplementation(async (media) =>
    media.itemId === "item-2"
      ? {
          ...nextPlaybackSource,
          ...media,
        }
      : {
          ...defaultPlaybackSource,
          ...media,
        },
  );
  getServerInfoMock.mockResolvedValue({
    ServerName: "Home Jellyfin",
    Version: "10.11.10",
  });
  getPublicUsersMock.mockResolvedValue([
    { Id: "user-1", Name: "Alex" },
    { Id: "user-2", Name: "Sam" },
  ]);
  startQuickConnectMock.mockResolvedValue({
    code: "ABC123",
    secret: "secret-1",
  });
  pollQuickConnectMock.mockResolvedValue({
    Authenticated: true,
    Secret: "secret-1",
  });
  authenticateQuickConnectMock.mockResolvedValue({
    AccessToken: "access-token",
    User: { Id: "user-1", Name: "Alex" },
  });
  reportPlaybackProgressMock.mockResolvedValue();
  reportPlaybackStartedMock.mockResolvedValue();
  reportPlaybackStoppedMock.mockResolvedValue();
  mockSecureStoreDeleteItemAsync.mockResolvedValue(undefined);
  mockSecureStoreGetItemAsync.mockResolvedValue(null);
  mockSecureStoreIsAvailableAsync.mockResolvedValue(true);
  mockSecureStoreSetItemAsync.mockResolvedValue(undefined);
  mockAsyncStorageGetItem.mockResolvedValue(null);
  mockAsyncStorageRemoveItem.mockResolvedValue(undefined);
  mockAsyncStorageSetItem.mockResolvedValue(undefined);
}

export function emitVideoEvent<TEventName extends MockVideoEventName>(
  eventName: TEventName,
  payload: MockVideoEventPayloads[TEventName],
) {
  act(() => {
    mockVideoEventListeners[eventName].forEach((listener) => {
      listener(payload);
    });
  });
}

export function SessionProbe() {
  const { session } = useSession();

  return (
    <Text>
      {session
        ? `Session: ${session.user.Name ?? session.user.Id}`
        : "No session"}
    </Text>
  );
}

export function QueueProbe() {
  const { queue } = useSession();

  return (
    <Text>Queue: {queue.lastCompletedSeriesId ?? "No completed series"}</Text>
  );
}

export function MediaProbe() {
  const { current } = useMedia();

  return <Text>{current ? `Media: ${current.title}` : "No media"}</Text>;
}

export function renderWithProviders(ui: ReactElement) {
  return render(
    <SessionProvider initialStatus="ready">
      <MediaProvider>{ui}</MediaProvider>
    </SessionProvider>,
  );
}

export function renderWithSessionRestore(
  ui: ReactElement,
  current: CurrentMedia | null = null,
) {
  return render(
    <SessionProvider>
      <MediaProvider initialCurrent={current}>{ui}</MediaProvider>
    </SessionProvider>,
  );
}

export function renderWithSession(
  ui: ReactElement,
  current: CurrentMedia | null = null,
  queue?: JellyfinQueue,
) {
  return render(
    <SessionProvider
      initialQueue={queue}
      initialSession={{ api, user: { Id: "user-1", Name: "Alex" } }}
    >
      <MediaProvider initialCurrent={current}>{ui}</MediaProvider>
    </SessionProvider>,
  );
}
