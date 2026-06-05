import { beforeEach, expect, it } from "@jest/globals";
import { screen, waitFor } from "@testing-library/react-native";

import {
  defaultMedia,
  mockRouter,
  mockVideoPlay,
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
