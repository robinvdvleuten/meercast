import { expect, it, jest } from "@jest/globals";
import { render, screen, userEvent } from "@testing-library/react-native";

import { mockConsoleError } from "./utils";
import { ErrorBoundary } from "../_layout";

it("renders a fallback and logs when a render error is caught", () => {
  const retry = jest.fn(() => Promise.resolve());

  render(<ErrorBoundary error={new Error("Boom")} retry={retry} />);

  expect(screen.getByText("Something went wrong.")).toBeTruthy();
  expect(mockConsoleError).toHaveBeenCalledWith(
    "[meercast]",
    "app.error_boundary",
    expect.objectContaining({ error: "Boom" }),
  );
});

it("retries when the fallback action is pressed", async () => {
  const user = userEvent.setup();
  const retry = jest.fn(() => Promise.resolve());

  render(<ErrorBoundary error={new Error("Boom")} retry={retry} />);

  await user.press(screen.getByRole("button", { name: "Try again" }));

  expect(retry).toHaveBeenCalledTimes(1);
});
