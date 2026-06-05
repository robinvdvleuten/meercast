import { beforeEach, expect, it } from "@jest/globals";
import { screen, userEvent, waitFor } from "@testing-library/react-native";

import {
  api,
  defaultMedia,
  findFirstTaggedVideoMock,
  getPlaybackSourceMock,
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
  expect(findFirstTaggedVideoMock).toHaveBeenCalledWith(api, "user-1");
  expect(getPlaybackSourceMock).toHaveBeenCalledWith(
    api,
    { Id: "item-1", Name: "Tagged Feature" },
    "user-1",
  );
});

it("uses current media without reloading when preview state already exists", async () => {
  renderWithSession(<PreviewScreen />, defaultMedia);

  expect(await screen.findByText("Tagged Feature")).toBeTruthy();
  expect(findFirstTaggedVideoMock).not.toHaveBeenCalled();
  expect(getPlaybackSourceMock).not.toHaveBeenCalled();
});

it("shows loading while fetching the meercast video", async () => {
  findFirstTaggedVideoMock.mockReturnValueOnce(new Promise(() => undefined));

  renderWithSession(<PreviewScreen />);

  expect(await screen.findByText("Loading meercast video...")).toBeTruthy();
});

it("allows playback without a show backdrop", async () => {
  getPlaybackSourceMock.mockResolvedValueOnce({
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
  findFirstTaggedVideoMock.mockRejectedValueOnce(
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
