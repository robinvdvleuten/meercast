import * as Crypto from "expo-crypto";
import * as SecureStore from "expo-secure-store";

export const JELLYFIN_DEVICE_ID_STORAGE_KEY = "meercast.jellyfin.deviceId";
export const JELLYFIN_DEVICE_ID_ERROR_MESSAGE =
  "Unable to load the Jellyfin device identity.";

export async function getOrCreateJellyfinDeviceId(): Promise<string> {
  try {
    const isAvailable = await SecureStore.isAvailableAsync();

    if (!isAvailable) {
      throw new Error(JELLYFIN_DEVICE_ID_ERROR_MESSAGE);
    }

    const existingDeviceId = await SecureStore.getItemAsync(
      JELLYFIN_DEVICE_ID_STORAGE_KEY,
    );

    if (existingDeviceId) {
      return existingDeviceId;
    }

    const deviceId = Crypto.randomUUID();

    await SecureStore.setItemAsync(JELLYFIN_DEVICE_ID_STORAGE_KEY, deviceId);

    return deviceId;
  } catch {
    throw new Error(JELLYFIN_DEVICE_ID_ERROR_MESSAGE);
  }
}
