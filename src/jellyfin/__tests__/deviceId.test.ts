import { beforeEach, expect, it, jest } from "@jest/globals";
import * as Crypto from "expo-crypto";
import * as SecureStore from "expo-secure-store";

import {
  getOrCreateJellyfinDeviceId,
  JELLYFIN_DEVICE_ID_ERROR_MESSAGE,
  JELLYFIN_DEVICE_ID_STORAGE_KEY,
} from "../deviceId";

jest.mock("expo-crypto", () => ({
  randomUUID: jest.fn(),
}));

jest.mock("expo-secure-store", () => ({
  getItemAsync: jest.fn(),
  isAvailableAsync: jest.fn(),
  setItemAsync: jest.fn(),
}));

const getItemAsyncMock = jest.mocked(SecureStore.getItemAsync);
const isAvailableAsyncMock = jest.mocked(SecureStore.isAvailableAsync);
const randomUUIDMock = jest.mocked(Crypto.randomUUID);
const setItemAsyncMock = jest.mocked(SecureStore.setItemAsync);

beforeEach(() => {
  jest.clearAllMocks();
  isAvailableAsyncMock.mockResolvedValue(true);
  randomUUIDMock.mockReturnValue("generated-device-id");
  setItemAsyncMock.mockResolvedValue(undefined);
});

it("returns an existing stored device id", async () => {
  getItemAsyncMock.mockResolvedValueOnce("stored-device-id");

  await expect(getOrCreateJellyfinDeviceId()).resolves.toBe("stored-device-id");

  expect(getItemAsyncMock).toHaveBeenCalledWith(JELLYFIN_DEVICE_ID_STORAGE_KEY);
  expect(randomUUIDMock).not.toHaveBeenCalled();
  expect(setItemAsyncMock).not.toHaveBeenCalled();
});

it("generates and persists a device id when none exists", async () => {
  getItemAsyncMock.mockResolvedValueOnce(null);

  await expect(getOrCreateJellyfinDeviceId()).resolves.toBe(
    "generated-device-id",
  );

  expect(setItemAsyncMock).toHaveBeenCalledWith(
    JELLYFIN_DEVICE_ID_STORAGE_KEY,
    "generated-device-id",
  );
});

it("treats a blank stored value as missing", async () => {
  getItemAsyncMock.mockResolvedValueOnce("");

  await expect(getOrCreateJellyfinDeviceId()).resolves.toBe(
    "generated-device-id",
  );

  expect(setItemAsyncMock).toHaveBeenCalledWith(
    JELLYFIN_DEVICE_ID_STORAGE_KEY,
    "generated-device-id",
  );
});

it("throws a domain error when SecureStore is unavailable", async () => {
  isAvailableAsyncMock.mockResolvedValueOnce(false);

  await expect(getOrCreateJellyfinDeviceId()).rejects.toThrow(
    JELLYFIN_DEVICE_ID_ERROR_MESSAGE,
  );
});

it("throws a domain error when reading the device id fails", async () => {
  getItemAsyncMock.mockRejectedValueOnce(new Error("Read failed"));

  await expect(getOrCreateJellyfinDeviceId()).rejects.toThrow(
    JELLYFIN_DEVICE_ID_ERROR_MESSAGE,
  );
});

it("throws a domain error when writing the generated device id fails", async () => {
  getItemAsyncMock.mockResolvedValueOnce(null);
  setItemAsyncMock.mockRejectedValueOnce(new Error("Write failed"));

  await expect(getOrCreateJellyfinDeviceId()).rejects.toThrow(
    JELLYFIN_DEVICE_ID_ERROR_MESSAGE,
  );
});
