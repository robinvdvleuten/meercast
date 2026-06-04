import { beforeEach, expect, it, jest } from '@jest/globals';
import { Jellyfin } from '@jellyfin/sdk';
import { getSystemApi } from '@jellyfin/sdk/lib/utils/api/system-api';

import { getServerInfo } from '../client';

jest.mock('@jellyfin/sdk', () => ({
  Jellyfin: jest.fn(),
}));

jest.mock('@jellyfin/sdk/lib/utils/api/system-api', () => ({
  getSystemApi: jest.fn(),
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
      OperatingSystem: string;
    };
  }>
>();
const api = { basePath: 'https://demo.jellyfin.org/stable' };

const JellyfinMock = Jellyfin as unknown as jest.Mock;
const getSystemApiMock = getSystemApi as unknown as jest.Mock;

beforeEach(() => {
  jest.clearAllMocks();

  JellyfinMock.mockImplementation(
    () =>
      ({
        createApi,
      }) as unknown as InstanceType<typeof Jellyfin>,
  );
  createApi.mockReturnValue(api);
  getSystemApiMock.mockReturnValue({ getPublicSystemInfo });
  getPublicSystemInfo.mockResolvedValue({
    data: {
      ServerName: 'Stable Demo',
      Version: '10.11.10',
      OperatingSystem: 'Linux',
    },
  });
});

it('fetches public system info from the Jellyfin demo server', async () => {
  await expect(getServerInfo()).resolves.toEqual({
    ServerName: 'Stable Demo',
    Version: '10.11.10',
  });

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
  expect(createApi).toHaveBeenCalledWith('https://demo.jellyfin.org/stable');
  expect(getSystemApiMock).toHaveBeenCalledWith(api);
  expect(getPublicSystemInfo).toHaveBeenCalledWith();
});
