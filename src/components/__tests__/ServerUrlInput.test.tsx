import { beforeEach, expect, it, jest } from "@jest/globals";
import {
  fireEvent,
  render,
  screen,
  userEvent,
} from "@testing-library/react-native";

import { ServerUrlInput } from "../ServerUrlInput";

beforeEach(() => {
  jest.useRealTimers();
});

it("reports each keystroke via onDraftChange without committing", async () => {
  const user = userEvent.setup();
  const onCommit = jest.fn();
  const onDraftChange = jest.fn();

  render(
    <ServerUrlInput
      canEdit
      onCommit={onCommit}
      onDraftChange={onDraftChange}
      serverUrl=""
    />,
  );

  const input = screen.getByLabelText("Jellyfin server URL");

  await user.type(input, "abc", { skipBlur: true });

  expect(onDraftChange.mock.calls).toEqual([["a"], ["ab"], ["abc"]]);
  expect(onCommit).not.toHaveBeenCalled();
  expect(input.props.value).toBe("abc");
});

it("commits the current draft on submit and on end-editing", () => {
  const onCommit = jest.fn();

  render(
    <ServerUrlInput
      canEdit
      onCommit={onCommit}
      onDraftChange={jest.fn()}
      serverUrl="http://jellyfin.local:8096"
    />,
  );

  const input = screen.getByLabelText("Jellyfin server URL");

  fireEvent(input, "submitEditing");
  fireEvent(input, "endEditing");

  expect(onCommit).toHaveBeenCalledTimes(2);
  expect(onCommit).toHaveBeenLastCalledWith("http://jellyfin.local:8096");
});

it("resyncs the displayed value on a serverUrl prop change without echoing onDraftChange", () => {
  const onDraftChange = jest.fn();

  const { rerender } = render(
    <ServerUrlInput
      canEdit
      onCommit={jest.fn()}
      onDraftChange={onDraftChange}
      serverUrl="http://first.local:8096"
    />,
  );

  expect(screen.getByLabelText("Jellyfin server URL").props.value).toBe(
    "http://first.local:8096",
  );

  rerender(
    <ServerUrlInput
      canEdit
      onCommit={jest.fn()}
      onDraftChange={onDraftChange}
      serverUrl="http://second.local:8096"
    />,
  );

  expect(screen.getByLabelText("Jellyfin server URL").props.value).toBe(
    "http://second.local:8096",
  );
  expect(onDraftChange).not.toHaveBeenCalled();
});

it("disables editing and focus when canEdit is false", () => {
  render(
    <ServerUrlInput
      canEdit={false}
      onCommit={jest.fn()}
      onDraftChange={jest.fn()}
      serverUrl="http://jellyfin.local:8096"
    />,
  );

  const input = screen.getByLabelText("Jellyfin server URL");

  expect(input.props.editable).toBe(false);
  expect(input.props.focusable).toBe(false);
});
