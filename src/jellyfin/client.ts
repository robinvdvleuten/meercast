import { Jellyfin } from '@jellyfin/sdk';
import { getSystemApi } from '@jellyfin/sdk/lib/utils/api/system-api';
import Constants from 'expo-constants';

const JELLYFIN_DEMO_URL = 'https://demo.jellyfin.org/stable';
const DEVELOPMENT_DEVICE_ID = 'meercast-demo-device';

export type ServerInfo = { ServerName?: string | null; Version?: string | null };

export async function getServerInfo(): Promise<ServerInfo> {
  const jellyfin = new Jellyfin({
    clientInfo: {
      name: 'Meercast',
      version: Constants.expoConfig?.version ?? '0.0.0',
    },
    deviceInfo: {
      name: 'Meercast Development Device',
      id: DEVELOPMENT_DEVICE_ID,
    },
  });

  const api = jellyfin.createApi(JELLYFIN_DEMO_URL);
  const { data } = await getSystemApi(api).getPublicSystemInfo();

  return {
    ServerName: data.ServerName,
    Version: data.Version,
  };
}
