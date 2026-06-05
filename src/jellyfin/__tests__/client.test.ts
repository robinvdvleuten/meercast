import { beforeEach, describe, expect, it, jest } from '@jest/globals';
import { Jellyfin } from '@jellyfin/sdk';
import type { ItemsApiGetItemsRequest } from '@jellyfin/sdk/lib/generated-client/api/items-api';
import type { MediaInfoApiGetPostedPlaybackInfoRequest } from '@jellyfin/sdk/lib/generated-client/api/media-info-api';
import { getItemsApi } from '@jellyfin/sdk/lib/utils/api/items-api';
import { getMediaInfoApi } from '@jellyfin/sdk/lib/utils/api/media-info-api';
import { getQuickConnectApi } from '@jellyfin/sdk/lib/utils/api/quick-connect-api';
import { getSystemApi } from '@jellyfin/sdk/lib/utils/api/system-api';
import { getUserApi } from '@jellyfin/sdk/lib/utils/api/user-api';

import {
  type JellyfinApi,
  authenticateQuickConnect,
  clearAccessToken,
  createJellyfinApi,
  findFirstTaggedVideo,
  getPlaybackSource,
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

jest.mock('@jellyfin/sdk/lib/utils/api/items-api', () => ({
  getItemsApi: jest.fn(),
}));

jest.mock('@jellyfin/sdk/lib/utils/api/media-info-api', () => ({
  getMediaInfoApi: jest.fn(),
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
const getItems = jest.fn<
  (request?: ItemsApiGetItemsRequest) => Promise<{
    data: {
      Items?: Array<{
        Id?: string;
        Name?: string | null;
      }>;
    };
  }>
>();
const getPostedPlaybackInfo = jest.fn<
  (request?: MediaInfoApiGetPostedPlaybackInfoRequest) => Promise<{
    data: {
      MediaSources?: Array<{
        TranscodingUrl?: string | null;
      }>;
      PlaySessionId?: string | null;
    };
  }>
>();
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
const getItemsApiMock = getItemsApi as unknown as jest.Mock;
const getMediaInfoApiMock = getMediaInfoApi as unknown as jest.Mock;
const getQuickConnectApiMock = getQuickConnectApi as unknown as jest.Mock;
const getSystemApiMock = getSystemApi as unknown as jest.Mock;
const getUserApiMock = getUserApi as unknown as jest.Mock;

beforeEach(() => {
  jest.clearAllMocks();
  api.accessToken = 'token';

  JellyfinMock.mockImplementation(() => ({ createApi }));
  createApi.mockReturnValue(api);
  getItemsApiMock.mockReturnValue({ getItems });
  getMediaInfoApiMock.mockReturnValue({ getPostedPlaybackInfo });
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
  getItems.mockResolvedValue({
    data: {
      Items: [{ Id: 'item-1', Name: 'Tagged Feature' }],
    },
  });
  getPostedPlaybackInfo.mockResolvedValue({
    data: {
      MediaSources: [{ TranscodingUrl: 'https://jellyfin.example.test/videos/item-1/master.m3u8' }],
      PlaySessionId: 'play-session-1',
    },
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

it('finds the first meercast-tagged video using server default order', async () => {
  await expect(findFirstTaggedVideo(api, 'user-1')).resolves.toEqual({
    Id: 'item-1',
    Name: 'Tagged Feature',
  });

  expect(getItemsApiMock).toHaveBeenCalledWith(api);
  expect(getItems).toHaveBeenCalledWith({
    includeItemTypes: ['Movie', 'Episode', 'Video', 'MusicVideo', 'Trailer'],
    limit: 1,
    mediaTypes: ['Video'],
    recursive: true,
    tags: ['meercast'],
    userId: 'user-1',
  });
  const request = getItems.mock.calls[0][0];

  if (!request) {
    throw new Error('Expected getItems to be called with a request.');
  }

  expect(request.sortBy).toBeUndefined();
  expect(request.sortOrder).toBeUndefined();
});

it('rejects when no meercast-tagged video exists', async () => {
  getItems.mockResolvedValueOnce({ data: { Items: [] } });

  await expect(findFirstTaggedVideo(api, 'user-1')).rejects.toThrow('No meercast video found.');
});

it('requires a transcoding URL for playback', async () => {
  await expect(getPlaybackSource(api, { Id: 'item-1', Name: 'Tagged Feature' }, 'user-1')).resolves.toEqual({
    itemId: 'item-1',
    playSessionId: 'play-session-1',
    title: 'Tagged Feature',
    uri: 'https://jellyfin.example.test/videos/item-1/master.m3u8',
  });

  expect(getMediaInfoApiMock).toHaveBeenCalledWith(api);
  expect(getPostedPlaybackInfo).toHaveBeenCalledWith({
    enableDirectPlay: false,
    enableDirectStream: false,
    enableTranscoding: true,
    itemId: 'item-1',
    userId: 'user-1',
  });
});

it('rejects playback when Jellyfin does not return a transcoding URL', async () => {
  getPostedPlaybackInfo.mockResolvedValueOnce({
    data: {
      MediaSources: [{}],
      PlaySessionId: 'play-session-1',
    },
  });

  await expect(getPlaybackSource(api, { Id: 'item-1', Name: 'Tagged Feature' }, 'user-1')).rejects.toThrow(
    'The meercast video does not have a transcoding URL.',
  );
});
