import { beforeEach, expect, it } from "@jest/globals";
import { screen, userEvent, waitFor } from "@testing-library/react-native";

import {
  defaultMedia,
  emitVideoEvent,
  getRankedNextPlaybackSourceMock,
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
  expect(mockVideoPlay).toHaveBeenCalled();
});

it("loads ranked next media from the authenticated session", async () => {
  renderWithSession(<PlayScreen />, defaultMedia);

  await screen.findByLabelText("Playing Tagged Feature");

  await waitFor(() => {
    expect(getRankedNextPlaybackSourceMock).toHaveBeenCalledWith(
      expect.anything(),
      "user-1",
      "item-1",
    );
  });
});

it("does not show up next before the final 30 seconds", async () => {
  renderWithSession(<PlayScreen />, defaultMedia);
  await screen.findByLabelText("Playing Tagged Feature");
  await waitFor(() => {
    expect(getRankedNextPlaybackSourceMock).toHaveBeenCalledWith(
      expect.anything(),
      "user-1",
      "item-1",
    );
  });

  emitVideoEvent("timeUpdate", { currentTime: 60 });

  expect(screen.queryByText("Up Next")).toBeNull();
});

it("shows the up next tile near the end with tvOS focus props", async () => {
  renderWithSession(<PlayScreen />, defaultMedia);
  await screen.findByLabelText("Playing Tagged Feature");
  await waitFor(() => {
    expect(getRankedNextPlaybackSourceMock).toHaveBeenCalledWith(
      expect.anything(),
      "user-1",
      "item-1",
    );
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
    expect(getRankedNextPlaybackSourceMock).toHaveBeenCalledWith(
      expect.anything(),
      "user-1",
      "item-1",
    );
  });

  emitVideoEvent("timeUpdate", { currentTime: 72 });
  await user.press(
    await screen.findByRole("button", { name: "Play next: Next Feature" }),
  );

  expect(await screen.findByLabelText("Playing Next Feature")).toBeTruthy();
  expect(mockVideoPlay.mock.calls.length).toBeGreaterThanOrEqual(2);
});

it("autoplays ranked next media when the current video ends naturally", async () => {
  renderWithSession(<PlayScreen />, defaultMedia);
  await screen.findByLabelText("Playing Tagged Feature");
  await waitFor(() => {
    expect(getRankedNextPlaybackSourceMock).toHaveBeenCalledWith(
      expect.anything(),
      "user-1",
      "item-1",
    );
  });

  emitVideoEvent("timeUpdate", { currentTime: 100 });
  emitVideoEvent("playToEnd", undefined);

  expect(await screen.findByLabelText("Playing Next Feature")).toBeTruthy();
});

it("hides up next when the ranked lookup fails", async () => {
  getRankedNextPlaybackSourceMock.mockRejectedValueOnce(
    new Error("Lookup failed"),
  );

  renderWithSession(<PlayScreen />, defaultMedia);
  await screen.findByLabelText("Playing Tagged Feature");

  emitVideoEvent("timeUpdate", { currentTime: 72 });

  await waitFor(() => {
    expect(getRankedNextPlaybackSourceMock).toHaveBeenCalled();
  });
  expect(screen.queryByText("Up Next")).toBeNull();
  expect(screen.getByLabelText("Playing Tagged Feature")).toBeTruthy();
});

it("keeps current end behavior when no ranked next media exists", async () => {
  getRankedNextPlaybackSourceMock.mockResolvedValueOnce(null);

  renderWithSession(<PlayScreen />, defaultMedia);
  await screen.findByLabelText("Playing Tagged Feature");

  emitVideoEvent("timeUpdate", { currentTime: 72 });

  await waitFor(() => {
    expect(getRankedNextPlaybackSourceMock).toHaveBeenCalled();
  });
  expect(screen.queryByText("Up Next")).toBeNull();

  emitVideoEvent("playToEnd", undefined);

  expect(screen.getByLabelText("Playing Tagged Feature")).toBeTruthy();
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
  getRankedNextPlaybackSourceMock.mockResolvedValueOnce(null);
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
