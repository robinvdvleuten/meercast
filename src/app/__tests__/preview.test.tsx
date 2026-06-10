import { beforeEach, expect, it } from "@jest/globals";
import { screen, userEvent, waitFor } from "@testing-library/react-native";

import {
  defaultMedia,
  getMeercastStartupMediaMock,
  getPlaybackSourceMock,
  MediaProbe,
  mockConsoleError,
  mockConsoleLog,
  mockRouter,
  mockSecureStoreDeleteItemAsync,
  mockSecureStoreGetItemAsync,
  mockSecureStoreSetItemAsync,
  renderWithProviders,
  renderWithSession,
  renderWithSessionRestore,
  resetAppRouteMocks,
  SessionProbe,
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
    excludedSeriesId: null,
    lastActiveItemId: null,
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
    excludedSeriesId: "show-previous",
    lastActiveItemId: "item-active",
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
    JSON.stringify({
      activeUserId: "user-1",
      serverUrl: "http://jellyfin.local:8096",
      users: {
        "user-1": {
          accessToken: "stored-token",
          queue: {
            lastCompletedItemId: null,
            lastCompletedSeriesId: null,
            updatedAt: null,
          },
          user: { Id: "user-1", Name: "Alex" },
        },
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
