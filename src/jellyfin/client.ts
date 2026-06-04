import { Jellyfin, type Api } from '@jellyfin/sdk';
import type { AuthenticationResult } from '@jellyfin/sdk/lib/generated-client/models/authentication-result';
import type { PublicSystemInfo } from '@jellyfin/sdk/lib/generated-client/models/public-system-info';
import type { QuickConnectResult } from '@jellyfin/sdk/lib/generated-client/models/quick-connect-result';
import type { UserDto } from '@jellyfin/sdk/lib/generated-client/models/user-dto';
import { getQuickConnectApi } from '@jellyfin/sdk/lib/utils/api/quick-connect-api';
import { getSystemApi } from '@jellyfin/sdk/lib/utils/api/system-api';
import { getUserApi } from '@jellyfin/sdk/lib/utils/api/user-api';
import Constants from 'expo-constants';

const DEVELOPMENT_DEVICE_ID = 'meercast-demo-device';

export type JellyfinApi = Api;
export type ServerInfo = Pick<PublicSystemInfo, 'ServerName' | 'Version'>;
export type PublicUser = Pick<UserDto, 'Id' | 'Name'>;
export type QuickConnectSession = {
  code: string;
  secret: string;
};
export type QuickConnectAuthResult = Pick<AuthenticationResult, 'AccessToken' | 'User'>;

export function normalizeServerUrl(serverUrl: string): string {
  const normalizedUrl = serverUrl.trim().replace(/\/+$/, '');

  if (!normalizedUrl) {
    throw new Error('Enter a Jellyfin server URL.');
  }

  return normalizedUrl;
}

export function createJellyfinApi(serverUrl: string): JellyfinApi {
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

  return jellyfin.createApi(normalizeServerUrl(serverUrl));
}

export async function getServerInfo(api: JellyfinApi): Promise<ServerInfo> {
  const { data } = await getSystemApi(api).getPublicSystemInfo();

  return {
    ServerName: data.ServerName,
    Version: data.Version,
  };
}

export async function getPublicUsers(api: JellyfinApi): Promise<PublicUser[]> {
  const { data } = await getUserApi(api).getPublicUsers();

  return data.map((user) => ({
    Id: user.Id,
    Name: user.Name,
  }));
}

export async function startQuickConnect(api: JellyfinApi): Promise<QuickConnectSession> {
  const quickConnectApi = getQuickConnectApi(api);
  const { data: isEnabled } = await quickConnectApi.getQuickConnectEnabled();

  if (!isEnabled) {
    throw new Error('Quick Connect is not enabled on this server.');
  }

  const { data } = await quickConnectApi.initiateQuickConnect();
  const code = data.Code;
  const secret = data.Secret;

  if (!code || !secret) {
    throw new Error('The server did not return a Quick Connect code.');
  }

  return { code, secret };
}

export async function pollQuickConnect(api: JellyfinApi, secret: string): Promise<QuickConnectResult> {
  const { data } = await getQuickConnectApi(api).getQuickConnectState({ secret });

  return data;
}

export async function authenticateQuickConnect(api: JellyfinApi, secret: string): Promise<QuickConnectAuthResult> {
  const { data } = await getUserApi(api).authenticateWithQuickConnect({
    quickConnectDto: {
      Secret: secret,
    },
  });

  return {
    AccessToken: data.AccessToken,
    User: data.User,
  };
}

export function clearAccessToken(api: JellyfinApi): void {
  api.accessToken = '';
}
