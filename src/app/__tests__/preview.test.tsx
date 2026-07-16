import { beforeEach, expect, it } from "@jest/globals";
import { act, screen, userEvent, waitFor } from "@testing-library/react-native";

import {
  defaultMedia,
  getMeercastStartupMediaMock,
  getRankedNextMediaMock,
  getPlaybackSourceMock,
  MediaProbe,
  mockConsoleError,
  mockConsoleLog,
  mockRouter,
  mockSecureStoreDeleteItemAsync,
  mockSecureStoreGetItemAsync,
  mockSecureStoreSetItemAsync,
  nextMedia,
  persistedUserSession,
  renderWithProviders,
  renderWithSession,
  renderWithSessionRestore,
  resetAppRouteMocks,
  SessionProbe,
  storedPersistedSession,
} from "./utils";
import PreviewScreen from "../preview";

beforeEach(() => {
  resetAppRouteMocks();
});

it("loads meercast media after authentication", async () => {
  renderWithSession(<PreviewScreen />);

  expect(await screen.findByText("Tagged Feature")).toBeTruthy();
  expect(screen.getByText("Babar")).toBeTruthy();
  expect(screen.getByText("23 min")).toBeTruthy();
  expect(screen.getByLabelText("Show backdrop")).toBeTruthy();
  expect(screen.getByLabelText("Tagged Feature thumbnail")).toBeTruthy();
  expect(getMeercastStartupMediaMock).toHaveBeenCalledWith({
    lastActiveItemId: null,
    recentItemIds: null,
    recentSeriesIds: null,
  });
  expect(getPlaybackSourceMock).not.toHaveBeenCalled();
  expect(mockConsoleLog).toHaveBeenCalledWith(
    "[meercast]",
    "preview.media_lookup_succeeded",
    expect.objectContaining({
      itemId: "[redacted]",
      seriesId: "[redacted]",
    }),
  );
});

it("uses current media without reloading when preview state already exists", async () => {
  renderWithSession(<PreviewScreen />, defaultMedia);

  expect(await screen.findByText("Tagged Feature")).toBeTruthy();
  expect(getMeercastStartupMediaMock).not.toHaveBeenCalled();
});

it("passes startup queue context to startup selection", async () => {
  renderWithSession(<PreviewScreen />, null, {
    lastActiveItemId: "item-active",
    lastActiveSeriesId: "show-active",
    lastActiveUpdatedAt: "2026-06-05T12:00:00.000Z",
    lastCompletedItemId: "item-previous",
    lastCompletedSeriesId: "show-previous",
    updatedAt: "2026-06-05T12:00:00.000Z",
  });

  await screen.findByText("Tagged Feature");

  expect(getMeercastStartupMediaMock).toHaveBeenCalledWith({
    lastActiveItemId: "item-active",
    recentItemIds: null,
    recentSeriesIds: ["show-previous"],
  });
});

it("shows loading while fetching the meercast video", async () => {
  getMeercastStartupMediaMock.mockReturnValueOnce(new Promise(() => undefined));

  renderWithSession(<PreviewScreen />);

  expect(await screen.findByText("Loading meercast video...")).toBeTruthy();
});

it("allows playback without a show backdrop", async () => {
  getMeercastStartupMediaMock.mockResolvedValueOnce({
    ...defaultMedia,
    backdropUri: null,
  });

  renderWithSession(<PreviewScreen />);

  expect(await screen.findByText("Tagged Feature")).toBeTruthy();
  expect(screen.getByRole("button", { name: "Play" }).props.focusable).toBe(
    true,
  );
  expect(
    screen.getByRole("button", { name: "Play" }).props.hasTVPreferredFocus,
  ).toBe(true);
});

it("shows Resume for partially played media", async () => {
  getMeercastStartupMediaMock.mockResolvedValueOnce({
    ...defaultMedia,
    resumePositionSeconds: 18,
  });

  renderWithSession(<PreviewScreen />);

  expect(await screen.findByRole("button", { name: "Resume" })).toBeTruthy();
  expect(screen.queryByRole("button", { name: "Play" })).toBeNull();
});

it("navigates to play when pressing Play", async () => {
  const user = userEvent.setup();

  renderWithSession(<PreviewScreen />);

  await user.press(await screen.findByRole("button", { name: "Play" }));

  expect(mockRouter.push).toHaveBeenCalledWith("/play");
});

it("shows Shuffle as a focusable secondary action", async () => {
  renderWithSession(<PreviewScreen />);

  await screen.findByText("Tagged Feature");

  const shuffleButton = screen.getByRole("button", { name: "Shuffle" });

  expect(shuffleButton.props.focusable).toBe(true);
  expect(shuffleButton.props.accessibilityState).toEqual({ disabled: false });
});

it("shuffles to the next ranked media without persisting or navigating", async () => {
  const user = userEvent.setup();

  renderWithSession(
    <>
      <PreviewScreen />
      <MediaProbe />
    </>,
  );

  expect(await screen.findByText("Tagged Feature")).toBeTruthy();

  await user.press(screen.getByRole("button", { name: "Shuffle" }));

  expect(await screen.findByText("Next Feature")).toBeTruthy();
  expect(screen.getByText("Media: Next Feature")).toBeTruthy();
  expect(getRankedNextMediaMock).toHaveBeenCalledWith(defaultMedia, {
    excludeItemIds: ["item-1"],
    excludeSeriesIds: ["show-1"],
    recentItemIds: null,
    recentSeriesIds: null,
  });
  expect(mockRouter.push).not.toHaveBeenCalledWith("/play");
  expect(mockSecureStoreSetItemAsync).not.toHaveBeenCalled();
  expect(mockSecureStoreDeleteItemAsync).not.toHaveBeenCalled();
  expect(mockConsoleLog).toHaveBeenCalledWith(
    "[meercast]",
    "preview.shuffle_succeeded",
    expect.objectContaining({
      itemId: "[redacted]",
      seriesId: "[redacted]",
    }),
  );
});

it("excludes skipped preview items and series from repeated shuffles", async () => {
  const user = userEvent.setup();
  const thirdMedia = {
    ...nextMedia,
    itemId: "item-3",
    seriesId: "show-3",
    title: "Third Feature",
  };

  getRankedNextMediaMock
    .mockResolvedValueOnce(nextMedia)
    .mockResolvedValueOnce(thirdMedia);

  renderWithSession(<PreviewScreen />);

  expect(await screen.findByText("Tagged Feature")).toBeTruthy();

  await user.press(screen.getByRole("button", { name: "Shuffle" }));

  expect(await screen.findByText("Next Feature")).toBeTruthy();

  await user.press(screen.getByRole("button", { name: "Shuffle" }));

  expect(await screen.findByText("Third Feature")).toBeTruthy();
  expect(getRankedNextMediaMock).toHaveBeenNthCalledWith(1, defaultMedia, {
    excludeItemIds: ["item-1"],
    excludeSeriesIds: ["show-1"],
    recentItemIds: null,
    recentSeriesIds: null,
  });
  expect(getRankedNextMediaMock).toHaveBeenNthCalledWith(2, nextMedia, {
    excludeItemIds: ["item-2", "item-1"],
    excludeSeriesIds: ["show-2", "show-1"],
    recentItemIds: null,
    recentSeriesIds: null,
  });
});

it("wraps shuffle exclusions and retries once when the queue is exhausted", async () => {
  const user = userEvent.setup();

  getRankedNextMediaMock
    .mockResolvedValueOnce(null)
    .mockResolvedValueOnce(nextMedia);

  renderWithSession(<PreviewScreen />);

  expect(await screen.findByText("Tagged Feature")).toBeTruthy();

  await user.press(screen.getByRole("button", { name: "Shuffle" }));

  expect(await screen.findByText("Next Feature")).toBeTruthy();
  expect(getRankedNextMediaMock).toHaveBeenNthCalledWith(2, defaultMedia, {
    excludeItemIds: ["item-1"],
    excludeSeriesIds: ["show-1"],
    recentItemIds: null,
    recentSeriesIds: null,
  });
  expect(mockConsoleLog).toHaveBeenCalledWith(
    "[meercast]",
    "preview.shuffle_exclusions_reset",
    expect.objectContaining({
      itemId: "[redacted]",
      seriesId: "[redacted]",
    }),
  );
});

it("keeps current media visible when shuffle finds no other media", async () => {
  const user = userEvent.setup();

  getRankedNextMediaMock
    .mockResolvedValueOnce(null)
    .mockResolvedValueOnce(null);

  renderWithSession(<PreviewScreen />);

  expect(await screen.findByText("Tagged Feature")).toBeTruthy();

  await user.press(screen.getByRole("button", { name: "Shuffle" }));

  expect(
    await screen.findByText("No other meercast video found."),
  ).toBeTruthy();
  expect(screen.getByText("Tagged Feature")).toBeTruthy();
  expect(getRankedNextMediaMock).toHaveBeenCalledTimes(2);
  expect(mockConsoleLog).toHaveBeenCalledWith(
    "[meercast]",
    "preview.shuffle_empty",
    expect.objectContaining({
      itemId: "[redacted]",
      seriesId: "[redacted]",
    }),
  );
});

it("keeps current media visible when shuffle fails", async () => {
  const user = userEvent.setup();

  getRankedNextMediaMock.mockRejectedValueOnce(new Error("Lookup failed"));

  renderWithSession(<PreviewScreen />);

  expect(await screen.findByText("Tagged Feature")).toBeTruthy();

  await user.press(screen.getByRole("button", { name: "Shuffle" }));

  expect(await screen.findByText("Lookup failed")).toBeTruthy();
  expect(screen.getByText("Tagged Feature")).toBeTruthy();
  expect(mockConsoleError).toHaveBeenCalledWith(
    "[meercast]",
    "preview.shuffle_failed",
    expect.objectContaining({
      error: "Lookup failed",
      itemId: "[redacted]",
      seriesId: "[redacted]",
    }),
  );
});

it("disables Shuffle while the next ranked media lookup is pending", async () => {
  const user = userEvent.setup();
  let resolveShuffle: (media: typeof nextMedia) => void = () => undefined;

  getRankedNextMediaMock.mockReturnValueOnce(
    new Promise((resolve) => {
      resolveShuffle = resolve;
    }),
  );

  renderWithSession(<PreviewScreen />);

  expect(await screen.findByText("Tagged Feature")).toBeTruthy();

  await user.press(screen.getByRole("button", { name: "Shuffle" }));

  const pendingButton = await screen.findByRole("button", {
    name: "Shuffling...",
  });

  expect(pendingButton.props.accessibilityState).toEqual({ disabled: true });

  await act(async () => {
    resolveShuffle(nextMedia);
  });

  expect(await screen.findByText("Next Feature")).toBeTruthy();
});

it("shows meercast lookup failures", async () => {
  getMeercastStartupMediaMock.mockRejectedValueOnce(
    new Error("No meercast video found."),
  );

  renderWithSession(<PreviewScreen />);

  expect(await screen.findByText("No meercast video found.")).toBeTruthy();
  expect(mockConsoleError).toHaveBeenCalledWith(
    "[meercast]",
    "preview.media_lookup_failed",
    expect.objectContaining({
      error: "No meercast video found.",
      userId: "[redacted]",
    }),
  );
});

it("redirects to auth when session is missing", async () => {
  renderWithProviders(<PreviewScreen />);

  await waitFor(() => {
    expect(mockRouter.replace).toHaveBeenCalledWith("/");
  });
});

it("clears active session and media when switching user", async () => {
  const user = userEvent.setup();

  mockSecureStoreGetItemAsync.mockResolvedValueOnce(
    storedPersistedSession({
      users: {
        "user-1": persistedUserSession(),
      },
    }),
  );

  renderWithSessionRestore(
    <>
      <PreviewScreen />
      <SessionProbe />
      <MediaProbe />
    </>,
    defaultMedia,
  );

  await screen.findByText("Session: Alex");

  await user.press(screen.getByRole("button", { name: "Switch user" }));

  expect(screen.getByText("No session")).toBeTruthy();
  expect(screen.getByText("No media")).toBeTruthy();
  expect(mockSecureStoreDeleteItemAsync).not.toHaveBeenCalled();
  expect(mockSecureStoreSetItemAsync).toHaveBeenCalledWith(
    "meercast.jellyfin.session",
    expect.stringContaining('"activeUserId":null'),
  );
  expect(mockRouter.replace).toHaveBeenCalledWith("/");
});

it("clears all saved sessions and media when changing server", async () => {
  const user = userEvent.setup();

  renderWithSession(
    <>
      <PreviewScreen />
      <SessionProbe />
      <MediaProbe />
    </>,
  );

  expect(await screen.findByText("Session: Alex")).toBeTruthy();
  expect(await screen.findByText("Media: Tagged Feature")).toBeTruthy();

  await user.press(screen.getByRole("button", { name: "Change server" }));

  expect(screen.getByText("No session")).toBeTruthy();
  expect(screen.getByText("No media")).toBeTruthy();
  expect(mockSecureStoreDeleteItemAsync).toHaveBeenCalledWith(
    "meercast.jellyfin.session",
  );
  expect(mockRouter.replace).toHaveBeenCalledWith("/");
});
