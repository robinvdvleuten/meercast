import { beforeEach, expect, it, jest } from "@jest/globals";
import { renderHook } from "@testing-library/react-native";

import { useSession } from "../../context/session";
import {
  type JellyfinApi,
  type JellyfinClient,
  createClient,
} from "../../jellyfin/client";
import { useJellyfinClient } from "../useJellyfinClient";

jest.mock("../../context/session", () => ({
  useSession: jest.fn(),
}));

jest.mock("../../jellyfin/client", () => ({
  createClient: jest.fn(),
}));

const useSessionMock = jest.mocked(useSession);
const createClientMock = jest.mocked(createClient);

const api = { accessToken: "" } as unknown as JellyfinApi;
const client = {} as JellyfinClient;

beforeEach(() => {
  jest.clearAllMocks();
});

it("creates a client bound to the active session", () => {
  createClientMock.mockReturnValue(client);
  useSessionMock.mockReturnValue({
    session: { api, user: { Id: "user-1", Name: "Alex" } },
  } as ReturnType<typeof useSession>);

  const { result } = renderHook(() => useJellyfinClient());

  expect(createClientMock).toHaveBeenCalledWith(api, "user-1");
  expect(result.current).toBe(client);
});

it("returns null when there is no active session", () => {
  useSessionMock.mockReturnValue({
    session: null,
  } as ReturnType<typeof useSession>);

  const { result } = renderHook(() => useJellyfinClient());

  expect(result.current).toBeNull();
  expect(createClientMock).not.toHaveBeenCalled();
});
