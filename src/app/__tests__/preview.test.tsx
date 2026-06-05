import { beforeEach, expect, it } from "@jest/globals";
import { screen, userEvent, waitFor } from "@testing-library/react-native";

import {
  api,
  defaultMedia,
  getRankedCurrentPlaybackSourceMock,
  MediaProbe,
  mockRouter,
  renderWithProviders,
  renderWithSession,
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
  expect(getRankedCurrentPlaybackSourceMock).toHaveBeenCalledWith(
    api,
    "user-1",
    { excludedSeriesId: null },
  );
});

it("uses current media without reloading when preview state already exists", async () => {
  renderWithSession(<PreviewScreen />, defaultMedia);

  expect(await screen.findByText("Tagged Feature")).toBeTruthy();
  expect(getRankedCurrentPlaybackSourceMock).not.toHaveBeenCalled();
});

it("passes the last completed series to ranked startup selection", async () => {
  renderWithSession(<PreviewScreen />, null, {
    lastCompletedItemId: "item-previous",
    lastCompletedSeriesId: "show-previous",
    updatedAt: "2026-06-05T12:00:00.000Z",
  });

  await screen.findByText("Tagged Feature");

  expect(getRankedCurrentPlaybackSourceMock).toHaveBeenCalledWith(
    api,
    "user-1",
    { excludedSeriesId: "show-previous" },
  );
});

it("shows loading while fetching the meercast video", async () => {
  getRankedCurrentPlaybackSourceMock.mockReturnValueOnce(
    new Promise(() => undefined),
  );

  renderWithSession(<PreviewScreen />);

  expect(await screen.findByText("Loading meercast video...")).toBeTruthy();
});

it("allows playback without a show backdrop", async () => {
  getRankedCurrentPlaybackSourceMock.mockResolvedValueOnce({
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

it("navigates to play when pressing Play", async () => {
  const user = userEvent.setup();

  renderWithSession(<PreviewScreen />);

  await user.press(await screen.findByRole("button", { name: "Play" }));

  expect(mockRouter.push).toHaveBeenCalledWith("/play");
});

it("shows meercast lookup failures", async () => {
  getRankedCurrentPlaybackSourceMock.mockRejectedValueOnce(
    new Error("No meercast video found."),
  );

  renderWithSession(<PreviewScreen />);

  expect(await screen.findByText("No meercast video found.")).toBeTruthy();
});

it("redirects to auth when session is missing", async () => {
  renderWithProviders(<PreviewScreen />);

  await waitFor(() => {
    expect(mockRouter.replace).toHaveBeenCalledWith("/");
  });
});

it("clears the session and media when changing server", async () => {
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
  expect(mockRouter.replace).toHaveBeenCalledWith("/");
});
