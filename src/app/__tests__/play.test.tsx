import { beforeEach, expect, it } from "@jest/globals";
import { act, screen, userEvent, waitFor } from "@testing-library/react-native";

import {
  defaultPlaybackSource,
  defaultMedia,
  emitVideoEvent,
  getPlaybackSourceMock,
  getRankedNextMediaMock,
  isKeepAwakeActive,
  mockAsyncStorageGetItem,
  mockAsyncStorageSetItem,
  mockConsoleError,
  mockConsoleLog,
  mockRouter,
  mockSecureStoreGetItemAsync,
  mockSecureStoreSetItemAsync,
  mockUseKeepAwake,
  mockVideoPlay,
  mockVideoPlayer,
  mockVideoPlayerSetup,
  mockVideoReplaceAsync,
  mockVideoSetCurrentTime,
  nextMedia,
  nextPlaybackSource,
  persistedUserSession,
  reportPlaybackProgressMock,
  reportPlaybackStartedMock,
  reportPlaybackStoppedMock,
  renderWithProviders,
  renderWithSession,
  renderWithSessionRestore,
  resetAppRouteMocks,
  storedPersistedSession,
  storedQueueStore,
  TEST_QUEUE_TIMESTAMP,
} from "./utils";
import PlayScreen from "../play";

const PLAYBACK_KEEP_AWAKE_TAG = "meercast.video.playback";

beforeEach(() => {
  resetAppRouteMocks();
});

function isSourceWithUri(
  source: unknown,
  uri: string,
): source is { uri: string } {
  return (
    typeof source === "object" &&
    source !== null &&
    "uri" in source &&
    source.uri === uri
  );
}

it("starts the current media", async () => {
  renderWithSession(<PlayScreen />, defaultMedia);

  expect(await screen.findByText("Starting playback...")).toBeTruthy();
  expect(getPlaybackSourceMock).toHaveBeenCalledWith(defaultMedia);
  expect(await screen.findByLabelText("Playing Tagged Feature")).toBeTruthy();
  expect(await screen.findByText("Video player fullscreen")).toBeTruthy();
  await waitFor(() => {
    expect(mockVideoPlay).toHaveBeenCalled();
  });
  expect(mockConsoleLog).toHaveBeenCalledWith(
    "[meercast]",
    "play.playback_source_lookup_succeeded",
    expect.objectContaining({
      itemId: "[redacted]",
      mediaSourceId: "medi...-1",
      playSessionId: "play...-1",
    }),
  );
});

it("keeps background playback disabled for local playback", async () => {
  renderWithSession(<PlayScreen />, defaultMedia);

  await screen.findByLabelText("Playing Tagged Feature");

  expect(mockVideoPlayer.allowsExternalPlayback).toBe(true);
  expect(mockVideoPlayer.staysActiveInBackground).toBe(false);
});

it("enables background playback only while AirPlay is active", async () => {
  renderWithSession(<PlayScreen />, defaultMedia);
  await screen.findByLabelText("Playing Tagged Feature");

  emitVideoEvent("isExternalPlaybackActiveChange", {
    isExternalPlaybackActive: true,
    oldIsExternalPlaybackActive: false,
  });

  expect(mockVideoPlayer.staysActiveInBackground).toBe(true);

  emitVideoEvent("isExternalPlaybackActiveChange", {
    isExternalPlaybackActive: false,
    oldIsExternalPlaybackActive: true,
  });

  expect(mockVideoPlayer.staysActiveInBackground).toBe(false);
});

it("initializes and cleans up active AirPlay background playback", async () => {
  mockVideoPlayer.isExternalPlaybackActive = true;

  const { unmount } = renderWithSession(<PlayScreen />, defaultMedia);
  await screen.findByLabelText("Playing Tagged Feature");

  expect(mockVideoPlayer.staysActiveInBackground).toBe(true);

  unmount();

  expect(mockVideoPlayer.staysActiveInBackground).toBe(false);
});

it("keeps the device awake only while playback is active", async () => {
  renderWithSession(<PlayScreen />, defaultMedia);
  await screen.findByLabelText("Playing Tagged Feature");

  expect(mockUseKeepAwake).not.toHaveBeenCalled();
  expect(isKeepAwakeActive(PLAYBACK_KEEP_AWAKE_TAG)).toBe(false);

  emitVideoEvent("playingChange", { isPlaying: true });

  await waitFor(() => {
    expect(isKeepAwakeActive(PLAYBACK_KEEP_AWAKE_TAG)).toBe(true);
  });
  expect(mockUseKeepAwake).toHaveBeenCalledWith(PLAYBACK_KEEP_AWAKE_TAG);

  emitVideoEvent("playingChange", { isPlaying: false });

  await waitFor(() => {
    expect(isKeepAwakeActive(PLAYBACK_KEEP_AWAKE_TAG)).toBe(false);
  });
});

it("releases keep-awake when playback ends naturally", async () => {
  getRankedNextMediaMock.mockResolvedValueOnce(null);

  renderWithSession(<PlayScreen />, defaultMedia);
  await screen.findByLabelText("Playing Tagged Feature");

  emitVideoEvent("playingChange", { isPlaying: true });
  await waitFor(() => {
    expect(isKeepAwakeActive(PLAYBACK_KEEP_AWAKE_TAG)).toBe(true);
  });

  emitVideoEvent("playToEnd", undefined);

  await waitFor(() => {
    expect(isKeepAwakeActive(PLAYBACK_KEEP_AWAKE_TAG)).toBe(false);
  });
});

it("releases keep-awake when playback unmounts", async () => {
  const { unmount } = renderWithSession(<PlayScreen />, defaultMedia);
  await screen.findByLabelText("Playing Tagged Feature");

  emitVideoEvent("playingChange", { isPlaying: true });
  await waitFor(() => {
    expect(isKeepAwakeActive(PLAYBACK_KEEP_AWAKE_TAG)).toBe(true);
  });

  unmount();

  expect(isKeepAwakeActive(PLAYBACK_KEEP_AWAKE_TAG)).toBe(false);
});

it("passes direct playback source metadata to Expo Video", async () => {
  getPlaybackSourceMock.mockResolvedValueOnce({
    ...defaultPlaybackSource,
    contentType: "progressive",
    headers: {
      Authorization: 'MediaBrowser Token="token"',
      "X-Media-Source": "direct",
    },
    playMethod: "DirectPlay",
    uri: "https://jellyfin.example.test/Videos/item-1/stream.mp4",
  });

  renderWithSession(<PlayScreen />, defaultMedia);

  expect(await screen.findByLabelText("Playing Tagged Feature")).toBeTruthy();
  await waitFor(() => {
    expect(mockVideoReplaceAsync).toHaveBeenCalledWith(
      expect.objectContaining({
        contentType: "progressive",
        headers: {
          Authorization: 'MediaBrowser Token="token"',
          "X-Media-Source": "direct",
        },
        uri: "https://jellyfin.example.test/Videos/item-1/stream.mp4",
      }),
    );
  });
});

it("resumes partially played media from its Jellyfin position", async () => {
  const resumedMedia = {
    ...defaultMedia,
    resumePositionSeconds: 18,
  };

  renderWithSession(<PlayScreen />, resumedMedia);

  expect(await screen.findByLabelText("Playing Tagged Feature")).toBeTruthy();
  await waitFor(() => {
    expect(mockVideoSetCurrentTime).toHaveBeenCalledWith(18);
  });
  expect(mockVideoSetCurrentTime.mock.invocationCallOrder[0]).toBeLessThan(
    mockVideoPlay.mock.invocationCallOrder[0],
  );
  expect(reportPlaybackStartedMock).toHaveBeenCalledWith(
    expect.objectContaining({
      itemId: "item-1",
      resumePositionSeconds: 18,
    }),
    18,
  );
});

it("shows playback source resolution failures on the play route", async () => {
  getPlaybackSourceMock.mockRejectedValueOnce(
    new Error("The meercast video does not have a transcoding URL."),
  );

  renderWithSession(<PlayScreen />, defaultMedia);

  expect(
    await screen.findByText(
      "The meercast video does not have a transcoding URL.",
    ),
  ).toBeTruthy();
  expect(screen.queryByLabelText("Playing Tagged Feature")).toBeNull();
  expect(mockConsoleError).toHaveBeenCalledWith(
    "[meercast]",
    "play.playback_source_lookup_failed",
    expect.objectContaining({
      error: "The meercast video does not have a transcoding URL.",
      itemId: "[redacted]",
    }),
  );
});

it("loads ranked next media from the authenticated session", async () => {
  renderWithSession(<PlayScreen />, defaultMedia);

  await screen.findByLabelText("Playing Tagged Feature");

  await waitFor(() => {
    expect(getRankedNextMediaMock).toHaveBeenCalledWith(defaultMedia, {
      recentItemIds: null,
      recentSeriesIds: null,
    });
  });
});

it("passes the persisted recent item history to ranked next selection", async () => {
  renderWithSession(<PlayScreen />, defaultMedia, {
    recentCompletedItemIds: ["item-previous"],
    recentCompletedSeriesIds: ["show-previous"],
  });

  await screen.findByLabelText("Playing Tagged Feature");

  await waitFor(() => {
    expect(getRankedNextMediaMock).toHaveBeenCalledWith(defaultMedia, {
      recentItemIds: ["item-previous"],
      recentSeriesIds: ["show-previous"],
    });
  });
});

it("does not show up next before the final 30 seconds", async () => {
  renderWithSession(<PlayScreen />, defaultMedia);
  await screen.findByLabelText("Playing Tagged Feature");
  await waitFor(() => {
    expect(getRankedNextMediaMock).toHaveBeenCalledWith(defaultMedia, {
      recentItemIds: null,
      recentSeriesIds: null,
    });
  });

  emitVideoEvent("timeUpdate", { currentTime: 60 });

  expect(screen.queryByText("Up Next")).toBeNull();
});

it("shows the up next tile near the end with tvOS focus props", async () => {
  renderWithSession(<PlayScreen />, defaultMedia);
  await screen.findByLabelText("Playing Tagged Feature");
  await waitFor(() => {
    expect(getRankedNextMediaMock).toHaveBeenCalledWith(defaultMedia, {
      recentItemIds: null,
      recentSeriesIds: null,
    });
  });

  emitVideoEvent("timeUpdate", { currentTime: 72 });

  expect(await screen.findByText("Up Next")).toBeTruthy();
  expect(screen.getByText("Next Feature")).toBeTruthy();
  expect(screen.getByLabelText("Next Feature thumbnail")).toBeTruthy();
  expect(screen.getByLabelText("Play next")).toBeTruthy();
  expect(
    screen.getByRole("button", { name: "Play next: Next Feature" }).props
      .focusable,
  ).toBe(true);
  expect(
    screen.getByRole("button", { name: "Play next: Next Feature" }).props
      .hasTVPreferredFocus,
  ).toBe(true);
});

it("plays the next media when pressing the up next tile", async () => {
  const user = userEvent.setup();

  renderWithSession(<PlayScreen />, defaultMedia);
  await screen.findByLabelText("Playing Tagged Feature");
  await waitFor(() => {
    expect(getRankedNextMediaMock).toHaveBeenCalledWith(defaultMedia, {
      recentItemIds: null,
      recentSeriesIds: null,
    });
  });

  emitVideoEvent("timeUpdate", { currentTime: 72 });
  await user.press(
    await screen.findByRole("button", { name: "Play next: Next Feature" }),
  );

  expect(await screen.findByLabelText("Playing Next Feature")).toBeTruthy();
});

it("autoplays ranked next media when the current video ends naturally", async () => {
  renderWithSession(<PlayScreen />, defaultMedia);
  await screen.findByLabelText("Playing Tagged Feature");
  await waitFor(() => {
    expect(getRankedNextMediaMock).toHaveBeenCalledWith(defaultMedia, {
      recentItemIds: null,
      recentSeriesIds: null,
    });
  });

  emitVideoEvent("timeUpdate", { currentTime: 100 });
  emitVideoEvent("playToEnd", undefined);

  expect(await screen.findByLabelText("Playing Next Feature")).toBeTruthy();
});

it("reuses one player and reports the previous session stopped before loading the next source", async () => {
  renderWithSession(<PlayScreen />, defaultMedia);
  await screen.findByLabelText("Playing Tagged Feature");
  await waitFor(() => {
    expect(getRankedNextMediaMock).toHaveBeenCalledWith(defaultMedia, {
      recentItemIds: null,
      recentSeriesIds: null,
    });
  });

  emitVideoEvent("timeUpdate", { currentTime: 100 });
  emitVideoEvent("playToEnd", undefined);

  expect(await screen.findByLabelText("Playing Next Feature")).toBeTruthy();
  expect(mockVideoPlayerSetup).toHaveBeenCalledTimes(1);
  expect(reportPlaybackStoppedMock).toHaveBeenCalledWith(
    defaultPlaybackSource,
    100,
    false,
  );

  const nextPlaybackSourceLookupCallOrder =
    getPlaybackSourceMock.mock.invocationCallOrder[1];
  const nextReplaceCallOrder =
    mockVideoReplaceAsync.mock.invocationCallOrder.find((_callOrder, index) =>
      isSourceWithUri(
        mockVideoReplaceAsync.mock.calls[index]?.[0],
        nextPlaybackSource.uri,
      ),
    );

  expect(nextReplaceCallOrder).toBeDefined();
  expect(reportPlaybackStoppedMock.mock.invocationCallOrder[0]).toBeLessThan(
    nextPlaybackSourceLookupCallOrder,
  );
  expect(reportPlaybackStoppedMock.mock.invocationCallOrder[0]).toBeLessThan(
    nextReplaceCallOrder ?? 0,
  );
});

it("prefetches the up next playback source near the end and swaps without a second lookup", async () => {
  renderWithSession(<PlayScreen />, defaultMedia);
  await screen.findByLabelText("Playing Tagged Feature");
  await waitFor(() => {
    expect(getRankedNextMediaMock).toHaveBeenCalled();
  });
  expect(getPlaybackSourceMock).toHaveBeenCalledTimes(1);

  emitVideoEvent("timeUpdate", { currentTime: 72 });

  await waitFor(() => {
    expect(getPlaybackSourceMock).toHaveBeenCalledWith(nextMedia);
  });
  expect(screen.getByLabelText("Playing Tagged Feature")).toBeTruthy();

  emitVideoEvent("timeUpdate", { currentTime: 100 });
  emitVideoEvent("playToEnd", undefined);

  expect(await screen.findByLabelText("Playing Next Feature")).toBeTruthy();
  expect(getPlaybackSourceMock).toHaveBeenCalledTimes(2);

  const nextReplaceCallOrder =
    mockVideoReplaceAsync.mock.invocationCallOrder.find((_callOrder, index) =>
      isSourceWithUri(
        mockVideoReplaceAsync.mock.calls[index]?.[0],
        nextPlaybackSource.uri,
      ),
    );

  expect(nextReplaceCallOrder).toBeDefined();
  expect(reportPlaybackStoppedMock.mock.invocationCallOrder[0]).toBeLessThan(
    nextReplaceCallOrder ?? 0,
  );
});

it("autoplays next media when the current video ends before the next lookup resolves", async () => {
  let resolveNextMedia: (media: typeof nextMedia) => void = () => undefined;
  getRankedNextMediaMock.mockReturnValueOnce(
    new Promise((resolve) => {
      resolveNextMedia = resolve;
    }),
  );

  renderWithSession(<PlayScreen />, defaultMedia);
  await screen.findByLabelText("Playing Tagged Feature");

  emitVideoEvent("timeUpdate", { currentTime: 100 });
  emitVideoEvent("playToEnd", undefined);

  await act(async () => {
    resolveNextMedia(nextMedia);
  });

  expect(await screen.findByLabelText("Playing Next Feature")).toBeTruthy();
});

it("persists last completed queue context when the video ends naturally", async () => {
  mockSecureStoreGetItemAsync.mockResolvedValueOnce(
    storedPersistedSession({
      users: {
        "user-1": persistedUserSession(),
        "user-2": persistedUserSession({
          accessToken: "sam-token",
          user: { Id: "user-2", Name: "Sam" },
        }),
      },
    }),
  );
  mockAsyncStorageGetItem.mockResolvedValueOnce(
    storedQueueStore({
      "user-1": {
        lastActiveItemId: "item-1",
        lastActiveSeriesId: "show-1",
        lastActiveUpdatedAt: TEST_QUEUE_TIMESTAMP,
      },
      "user-2": {
        lastCompletedItemId: "sam-item",
        lastCompletedSeriesId: "sam-show",
        updatedAt: TEST_QUEUE_TIMESTAMP,
      },
    }),
  );

  renderWithSessionRestore(<PlayScreen />, defaultMedia);
  await screen.findByLabelText("Playing Tagged Feature");

  emitVideoEvent("playToEnd", undefined);

  await waitFor(() => {
    expect(mockAsyncStorageSetItem).toHaveBeenCalledWith(
      "meercast.jellyfin.queues",
      expect.stringContaining('"lastCompletedItemId":"item-1"'),
    );
  });

  const [, storedQueues] =
    mockAsyncStorageSetItem.mock.calls[
      mockAsyncStorageSetItem.mock.calls.length - 1
    ];
  const parsedQueues = JSON.parse(storedQueues);

  expect(parsedQueues.queues["user-1"]).toEqual(
    expect.objectContaining({
      lastActiveItemId: null,
      lastActiveSeriesId: null,
      lastActiveUpdatedAt: null,
      lastCompletedItemId: "item-1",
      lastCompletedSeriesId: "show-1",
      recentCompletedItemIds: ["item-1"],
      recentCompletedSeriesIds: ["show-1"],
    }),
  );
  expect(parsedQueues.queues["user-2"]).toEqual(
    expect.objectContaining({
      lastCompletedItemId: "sam-item",
      lastCompletedSeriesId: "sam-show",
      updatedAt: TEST_QUEUE_TIMESTAMP,
    }),
  );
});

it("persists last active queue context while playback is partially watched", async () => {
  mockSecureStoreGetItemAsync.mockResolvedValueOnce(storedPersistedSession());
  mockAsyncStorageGetItem.mockResolvedValueOnce(
    storedQueueStore({
      "user-1": {
        lastCompletedItemId: "completed-item",
        lastCompletedSeriesId: "completed-show",
        updatedAt: TEST_QUEUE_TIMESTAMP,
      },
    }),
  );

  renderWithSessionRestore(<PlayScreen />, defaultMedia);
  await screen.findByLabelText("Playing Tagged Feature");

  emitVideoEvent("playingChange", { isPlaying: true });
  emitVideoEvent("timeUpdate", { currentTime: 20 });
  emitVideoEvent("timeUpdate", { currentTime: 30 });
  emitVideoEvent("timeUpdate", { currentTime: 42 });

  expect(mockAsyncStorageSetItem).not.toHaveBeenCalled();
  expect(mockSecureStoreSetItemAsync).not.toHaveBeenCalled();

  emitVideoEvent("playingChange", { isPlaying: false });

  await waitFor(() => {
    expect(mockAsyncStorageSetItem).toHaveBeenCalledWith(
      "meercast.jellyfin.queues",
      expect.stringContaining('"lastActiveItemId":"item-1"'),
    );
  });
  expect(mockSecureStoreSetItemAsync).not.toHaveBeenCalled();

  const [, storedQueues] =
    mockAsyncStorageSetItem.mock.calls[
      mockAsyncStorageSetItem.mock.calls.length - 1
    ];
  const parsedQueues = JSON.parse(storedQueues);

  expect(parsedQueues.queues["user-1"]).toEqual(
    expect.objectContaining({
      lastActiveItemId: "item-1",
      lastActiveSeriesId: "show-1",
      lastCompletedItemId: "completed-item",
      lastCompletedSeriesId: "completed-show",
    }),
  );

  const writeCountAfterFirstPause = mockAsyncStorageSetItem.mock.calls.length;

  emitVideoEvent("playingChange", { isPlaying: true });
  emitVideoEvent("timeUpdate", { currentTime: 55 });
  emitVideoEvent("playingChange", { isPlaying: false });

  await waitFor(() => {
    expect(reportPlaybackProgressMock).toHaveBeenCalledWith(
      expect.objectContaining({ itemId: "item-1" }),
      55,
      true,
    );
  });
  expect(mockAsyncStorageSetItem).toHaveBeenCalledTimes(
    writeCountAfterFirstPause,
  );
});

it("hides up next when the ranked lookup fails", async () => {
  getRankedNextMediaMock.mockRejectedValueOnce(new Error("Lookup failed"));

  renderWithSession(<PlayScreen />, defaultMedia);
  await screen.findByLabelText("Playing Tagged Feature");

  emitVideoEvent("timeUpdate", { currentTime: 72 });

  await waitFor(() => {
    expect(getRankedNextMediaMock).toHaveBeenCalled();
  });
  expect(screen.queryByText("Up Next")).toBeNull();
  expect(screen.getByLabelText("Playing Tagged Feature")).toBeTruthy();
  expect(mockConsoleError).toHaveBeenCalledWith(
    "[meercast]",
    "play.next_media_lookup_failed",
    expect.objectContaining({
      error: "Lookup failed",
      itemId: "[redacted]",
    }),
  );
});

it("keeps current end behavior when no ranked next media exists", async () => {
  getRankedNextMediaMock.mockResolvedValueOnce(null);

  renderWithSession(<PlayScreen />, defaultMedia);
  await screen.findByLabelText("Playing Tagged Feature");

  emitVideoEvent("timeUpdate", { currentTime: 72 });

  await waitFor(() => {
    expect(getRankedNextMediaMock).toHaveBeenCalled();
  });
  expect(screen.queryByText("Up Next")).toBeNull();

  emitVideoEvent("playToEnd", undefined);

  expect(screen.getByLabelText("Playing Tagged Feature")).toBeTruthy();
});

it("reports playback start once when the playback source is ready", async () => {
  renderWithSession(<PlayScreen />, defaultMedia);
  await screen.findByLabelText("Playing Tagged Feature");

  emitVideoEvent("playingChange", { isPlaying: true });
  emitVideoEvent("playingChange", { isPlaying: true });

  expect(reportPlaybackStartedMock).toHaveBeenCalledTimes(1);
  expect(reportPlaybackStartedMock).toHaveBeenCalledWith(
    defaultPlaybackSource,
    0,
  );
});

it("reports playback progress from time updates", async () => {
  renderWithSession(<PlayScreen />, defaultMedia);
  await screen.findByLabelText("Playing Tagged Feature");

  emitVideoEvent("playingChange", { isPlaying: true });
  emitVideoEvent("timeUpdate", { currentTime: 42 });

  expect(reportPlaybackProgressMock).toHaveBeenCalledWith(
    defaultPlaybackSource,
    42,
    false,
  );
});

it("reports paused and resumed progress", async () => {
  renderWithSession(<PlayScreen />, defaultMedia);
  await screen.findByLabelText("Playing Tagged Feature");

  emitVideoEvent("playingChange", { isPlaying: true });
  emitVideoEvent("timeUpdate", { currentTime: 12 });
  emitVideoEvent("playingChange", { isPlaying: false });
  emitVideoEvent("playingChange", { isPlaying: true });

  expect(reportPlaybackProgressMock).toHaveBeenCalledWith(
    defaultPlaybackSource,
    12,
    true,
  );
  expect(reportPlaybackProgressMock).toHaveBeenCalledWith(
    defaultPlaybackSource,
    12,
    false,
  );
});

it("reports playback stopped once when the video ends", async () => {
  getRankedNextMediaMock.mockResolvedValueOnce(null);
  const { unmount } = renderWithSession(<PlayScreen />, defaultMedia);
  await screen.findByLabelText("Playing Tagged Feature");

  emitVideoEvent("timeUpdate", { currentTime: 84 });
  emitVideoEvent("playToEnd", undefined);
  unmount();

  expect(reportPlaybackStoppedMock).toHaveBeenCalledTimes(1);
  expect(reportPlaybackStoppedMock).toHaveBeenCalledWith(
    defaultPlaybackSource,
    84,
    false,
  );
});

it("reports playback stopped on unmount with the last known position", async () => {
  const { unmount } = renderWithSession(<PlayScreen />, defaultMedia);
  await screen.findByLabelText("Playing Tagged Feature");

  emitVideoEvent("timeUpdate", { currentTime: 21 });
  unmount();

  expect(reportPlaybackStoppedMock).toHaveBeenCalledWith(
    defaultPlaybackSource,
    21,
    false,
  );
});

it("keeps playback visible when reporting fails", async () => {
  reportPlaybackStartedMock.mockRejectedValueOnce(
    new Error("Reporting failed"),
  );

  renderWithSession(<PlayScreen />, defaultMedia);
  expect(await screen.findByLabelText("Playing Tagged Feature")).toBeTruthy();

  emitVideoEvent("playingChange", { isPlaying: true });

  await waitFor(() => {
    expect(mockConsoleError).toHaveBeenCalledWith(
      "[meercast]",
      "video.reporting_start_failed",
      expect.objectContaining({
        error: "Reporting failed",
      }),
    );
  });
});

it("redirects to preview when current media is missing", async () => {
  renderWithSession(<PlayScreen />);

  await waitFor(() => {
    expect(mockRouter.replace).toHaveBeenCalledWith("/preview");
  });
});

it("redirects to auth when session is missing", async () => {
  renderWithProviders(<PlayScreen />);

  await waitFor(() => {
    expect(mockRouter.replace).toHaveBeenCalledWith("/");
  });
});
