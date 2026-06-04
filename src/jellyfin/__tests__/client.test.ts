import { beforeEach, describe, expect, it, jest } from '@jest/globals';
import { Jellyfin } from '@jellyfin/sdk';
import { getQuickConnectApi } from '@jellyfin/sdk/lib/utils/api/quick-connect-api';
import { getSystemApi } from '@jellyfin/sdk/lib/utils/api/system-api';
import { getUserApi } from '@jellyfin/sdk/lib/utils/api/user-api';

import {
  type JellyfinApi,
  authenticateQuickConnect,
  clearAccessToken,
  createJellyfinApi,
  getPublicUsers,
  getServerInfo,
  normalizeServerUrl,
  pollQuickConnect,
  startQuickConnect,
} from '../client';

jest.mock('@jellyfin/sdk', () => ({
  Jellyfin: jest.fn(),
}));

jest.mock('@jellyfin/sdk/lib/utils/api/quick-connect-api', () => ({
  getQuickConnectApi: jest.fn(),
}));

jest.mock('@jellyfin/sdk/lib/utils/api/system-api', () => ({
  getSystemApi: jest.fn(),
}));

jest.mock('@jellyfin/sdk/lib/utils/api/user-api', () => ({
  getUserApi: jest.fn(),
}));

jest.mock('expo-constants', () => ({
  __esModule: true,
  default: {
    expoConfig: {
      version: '1.2.3',
    },
  },
}));

const createApi = jest.fn();
const getPublicSystemInfo = jest.fn<
  () => Promise<{
    data: {
      ServerName: string;
      Version: string;
    };
  }>
>();
const getPublicUsersMock = jest.fn<
  () => Promise<{
    data: Array<{
      Id: string;
      Name: string;
      Policy: object;
    }>;
  }>
>();
const getQuickConnectEnabled = jest.fn<() => Promise<{ data: boolean }>>();
const initiateQuickConnect = jest.fn<
  () => Promise<{
    data: {
      Code?: string;
      Secret?: string;
    };
  }>
>();
const getQuickConnectState = jest.fn<
  () => Promise<{
    data: {
      Authenticated: boolean;
      Secret: string;
    };
  }>
>();
const authenticateWithQuickConnect = jest.fn<
  () => Promise<{
    data: {
      AccessToken: string;
      User: {
        Id: string;
        Name: string;
      };
    };
  }>
>();
const api = { accessToken: '', basePath: 'https://jellyfin.example.test' } as unknown as JellyfinApi;

const JellyfinMock = Jellyfin as unknown as jest.Mock;
const getQuickConnectApiMock = getQuickConnectApi as unknown as jest.Mock;
const getSystemApiMock = getSystemApi as unknown as jest.Mock;
const getUserApiMock = getUserApi as unknown as jest.Mock;

beforeEach(() => {
  jest.clearAllMocks();
  api.accessToken = 'token';

  JellyfinMock.mockImplementation(() => ({ createApi }));
  createApi.mockReturnValue(api);
  getSystemApiMock.mockReturnValue({ getPublicSystemInfo });
  getUserApiMock.mockReturnValue({ getPublicUsers: getPublicUsersMock, authenticateWithQuickConnect });
  getQuickConnectApiMock.mockReturnValue({ getQuickConnectEnabled, initiateQuickConnect, getQuickConnectState });
  getPublicSystemInfo.mockResolvedValue({
    data: {
      ServerName: 'Home Jellyfin',
      Version: '10.11.10',
    },
  });
  getPublicUsersMock.mockResolvedValue({
    data: [
      { Id: 'user-1', Name: 'Alex', Policy: {} },
      { Id: 'user-2', Name: 'Sam', Policy: {} },
    ],
  });
  getQuickConnectEnabled.mockResolvedValue({ data: true });
  initiateQuickConnect.mockResolvedValue({ data: { Code: 'ABC123', Secret: 'secret-1' } });
  getQuickConnectState.mockResolvedValue({ data: { Authenticated: true, Secret: 'secret-1' } });
  authenticateWithQuickConnect.mockResolvedValue({
    data: {
      AccessToken: 'access-token',
      User: { Id: 'user-1', Name: 'Alex' },
    },
  });
});

describe('createJellyfinApi', () => {
  it('normalizes user-entered server URLs before creating an API instance', () => {
    expect(createJellyfinApi('  http://192.0.2.10:8096///  ')).toBe(api);

    expect(JellyfinMock).toHaveBeenCalledWith({
      clientInfo: {
        name: 'Meercast',
        version: '1.2.3',
      },
      deviceInfo: {
        name: 'Meercast Development Device',
        id: 'meercast-demo-device',
      },
    });
    expect(createApi).toHaveBeenCalledWith('http://192.0.2.10:8096');
  });

  it('rejects an empty server URL', () => {
    expect(() => normalizeServerUrl('   ')).toThrow('Enter a Jellyfin server URL.');
  });
});

it('fetches public system info for a provided API instance', async () => {
  await expect(getServerInfo(api)).resolves.toEqual({
    ServerName: 'Home Jellyfin',
    Version: '10.11.10',
  });

  expect(getSystemApiMock).toHaveBeenCalledWith(api);
  expect(getPublicSystemInfo).toHaveBeenCalledWith();
});

it('fetches public users for a provided API instance', async () => {
  await expect(getPublicUsers(api)).resolves.toEqual([
    { Id: 'user-1', Name: 'Alex' },
    { Id: 'user-2', Name: 'Sam' },
  ]);

  expect(getUserApiMock).toHaveBeenCalledWith(api);
  expect(getPublicUsersMock).toHaveBeenCalledWith();
});

it('starts Quick Connect when enabled', async () => {
  await expect(startQuickConnect(api)).resolves.toEqual({
    code: 'ABC123',
    secret: 'secret-1',
  });

  expect(getQuickConnectApiMock).toHaveBeenCalledWith(api);
  expect(getQuickConnectEnabled).toHaveBeenCalledWith();
  expect(initiateQuickConnect).toHaveBeenCalledWith();
});

it('rejects Quick Connect when the server has it disabled', async () => {
  getQuickConnectEnabled.mockResolvedValueOnce({ data: false });

  await expect(startQuickConnect(api)).rejects.toThrow('Quick Connect is not enabled on this server.');
  expect(initiateQuickConnect).not.toHaveBeenCalled();
});

it('polls Quick Connect state with the secret request shape', async () => {
  await expect(pollQuickConnect(api, 'secret-1')).resolves.toEqual({
    Authenticated: true,
    Secret: 'secret-1',
  });

  expect(getQuickConnectState).toHaveBeenCalledWith({ secret: 'secret-1' });
});

it('authenticates with Quick Connect using the secret request shape', async () => {
  await expect(authenticateQuickConnect(api, 'secret-1')).resolves.toEqual({
    AccessToken: 'access-token',
    User: { Id: 'user-1', Name: 'Alex' },
  });

  expect(authenticateWithQuickConnect).toHaveBeenCalledWith({
    quickConnectDto: {
      Secret: 'secret-1',
    },
  });
});

it('clears memory-only access token state', () => {
  clearAccessToken(api);

  expect(api.accessToken).toBe('');
});
