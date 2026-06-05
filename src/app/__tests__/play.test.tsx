import { beforeEach, expect, it } from "@jest/globals";
import { screen, waitFor } from "@testing-library/react-native";

import {
  defaultMedia,
  emitVideoEvent,
  mockRouter,
  mockVideoPlay,
  reportPlaybackProgressMock,
  reportPlaybackStartedMock,
  reportPlaybackStoppedMock,
  renderWithProviders,
  renderWithSession,
  resetAppRouteMocks,
} from "./utils";
import PlayScreen from "../play";

beforeEach(() => {
  resetAppRouteMocks();
});

it("starts the current media", async () => {
  renderWithSession(<PlayScreen />, defaultMedia);

  expect(await screen.findByLabelText("Playing Tagged Feature")).toBeTruthy();
  expect(mockVideoPlay).toHaveBeenCalledTimes(1);
});

it("reports playback start once on first playing event", async () => {
  renderWithSession(<PlayScreen />, defaultMedia);
  await screen.findByLabelText("Playing Tagged Feature");

  emitVideoEvent("playingChange", { isPlaying: true });
  emitVideoEvent("playingChange", { isPlaying: true });

  expect(reportPlaybackStartedMock).toHaveBeenCalledTimes(1);
  expect(reportPlaybackStartedMock).toHaveBeenCalledWith(
    expect.anything(),
    defaultMedia,
    0,
  );
});

it("reports playback progress from time updates", async () => {
  renderWithSession(<PlayScreen />, defaultMedia);
  await screen.findByLabelText("Playing Tagged Feature");

  emitVideoEvent("playingChange", { isPlaying: true });
  emitVideoEvent("timeUpdate", { currentTime: 42 });

  expect(reportPlaybackProgressMock).toHaveBeenCalledWith(
    expect.anything(),
    defaultMedia,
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
    expect.anything(),
    defaultMedia,
    12,
    true,
  );
  expect(reportPlaybackProgressMock).toHaveBeenCalledWith(
    expect.anything(),
    defaultMedia,
    12,
    false,
  );
});

it("reports playback stopped once when the video ends", async () => {
  const { unmount } = renderWithSession(<PlayScreen />, defaultMedia);
  await screen.findByLabelText("Playing Tagged Feature");

  emitVideoEvent("timeUpdate", { currentTime: 84 });
  emitVideoEvent("playToEnd", undefined);
  unmount();

  expect(reportPlaybackStoppedMock).toHaveBeenCalledTimes(1);
  expect(reportPlaybackStoppedMock).toHaveBeenCalledWith(
    expect.anything(),
    defaultMedia,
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
    expect.anything(),
    defaultMedia,
    21,
    false,
  );
});

it("keeps playback visible when reporting fails", async () => {
  reportPlaybackStartedMock.mockRejectedValueOnce(
    new Error("Reporting failed"),
  );

  renderWithSession(<PlayScreen />, defaultMedia);
  emitVideoEvent("playingChange", { isPlaying: true });

  expect(await screen.findByLabelText("Playing Tagged Feature")).toBeTruthy();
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
