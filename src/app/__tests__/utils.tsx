import { jest } from '@jest/globals';
import { render } from '@testing-library/react-native';
import { useEffect, useState, type PropsWithChildren, type ReactElement } from 'react';
import { Text } from 'react-native';

import { MediaProvider, type CurrentMedia, useMedia } from '../context/media';
import { SessionProvider, useSession } from '../context/session';
import {
  type JellyfinApi,
  authenticateQuickConnect,
  clearAccessToken,
  createJellyfinApi,
  findFirstTaggedVideo,
  getPlaybackSource,
  getPublicUsers,
  getServerInfo,
  pollQuickConnect,
  startQuickConnect,
} from '../../jellyfin/client';

export const mockVideoPlay = jest.fn();
export const mockRouter = {
  push: jest.fn(),
  replace: jest.fn(),
};

jest.mock('expo-router', () => ({
  useRouter: () => mockRouter,
}));

jest.mock('expo-video', () => ({
  useVideoPlayer: jest.fn((_source: unknown, setup?: (player: { play: () => void }) => void) => {
    const player = { play: mockVideoPlay };

    setup?.(player);

    return player;
  }),
  VideoView: ({ accessibilityLabel }: { accessibilityLabel?: string }) => {
    const React = require('react');
    const { Text: MockText } = require('react-native');

    return React.createElement(MockText, { accessibilityLabel }, 'Video player');
  },
}));

jest.mock('../../jellyfin/client', () => ({
  authenticateQuickConnect: jest.fn(),
  clearAccessToken: jest.fn(),
  createJellyfinApi: jest.fn(),
  findFirstTaggedVideo: jest.fn(),
  getPlaybackSource: jest.fn(),
  getPublicUsers: jest.fn(),
  getServerInfo: jest.fn(),
  pollQuickConnect: jest.fn(),
  startQuickConnect: jest.fn(),
}));

export const api = { accessToken: '' } as unknown as JellyfinApi;
export const createJellyfinApiMock = jest.mocked(createJellyfinApi);
export const findFirstTaggedVideoMock = jest.mocked(findFirstTaggedVideo);
export const getPlaybackSourceMock = jest.mocked(getPlaybackSource);
export const getServerInfoMock = jest.mocked(getServerInfo);
export const getPublicUsersMock = jest.mocked(getPublicUsers);
export const startQuickConnectMock = jest.mocked(startQuickConnect);
export const pollQuickConnectMock = jest.mocked(pollQuickConnect);
export const authenticateQuickConnectMock = jest.mocked(authenticateQuickConnect);
export const clearAccessTokenMock = jest.mocked(clearAccessToken);

export const defaultMedia: CurrentMedia = {
  backdropUri: 'https://jellyfin.example.test/Items/show-1/Images/Backdrop?tag=show-backdrop',
  itemId: 'item-1',
  playSessionId: 'play-session-1',
  runtimeLabel: '23 min',
  seriesName: 'Babar',
  thumbnailUri: 'https://jellyfin.example.test/Items/item-1/Images/Primary?tag=primary',
  title: 'Tagged Feature',
  uri: 'https://jellyfin.example.test/videos/item-1/master.m3u8',
};

export function resetAppRouteMocks() {
  jest.clearAllMocks();
  mockVideoPlay.mockClear();

  createJellyfinApiMock.mockReturnValue(api);
  findFirstTaggedVideoMock.mockResolvedValue({ Id: 'item-1', Name: 'Tagged Feature' });
  getPlaybackSourceMock.mockResolvedValue(defaultMedia);
  getServerInfoMock.mockResolvedValue({
    ServerName: 'Home Jellyfin',
    Version: '10.11.10',
  });
  getPublicUsersMock.mockResolvedValue([
    { Id: 'user-1', Name: 'Alex' },
    { Id: 'user-2', Name: 'Sam' },
  ]);
  startQuickConnectMock.mockResolvedValue({ code: 'ABC123', secret: 'secret-1' });
  pollQuickConnectMock.mockResolvedValue({ Authenticated: true, Secret: 'secret-1' });
  authenticateQuickConnectMock.mockResolvedValue({
    AccessToken: 'access-token',
    User: { Id: 'user-1', Name: 'Alex' },
  });
}

export function SessionProbe() {
  const { session } = useSession();

  return <Text>{session ? `Session: ${session.user.Name ?? session.user.Id}` : 'No session'}</Text>;
}

export function MediaProbe() {
  const { current } = useMedia();

  return <Text>{current ? `Media: ${current.title}` : 'No media'}</Text>;
}

function SeedSession({ children, current }: PropsWithChildren<{ current?: CurrentMedia | null }>) {
  const { setCurrent } = useMedia();
  const { setSession } = useSession();
  const [isReady, setIsReady] = useState(false);

  useEffect(() => {
    setSession({ api, user: { Id: 'user-1', Name: 'Alex' } });

    if (current) {
      setCurrent(current);
    }

    setIsReady(true);
  }, [current, setCurrent, setSession]);

  return isReady ? <>{children}</> : null;
}

export function renderWithProviders(ui: ReactElement) {
  return render(
    <SessionProvider>
      <MediaProvider>{ui}</MediaProvider>
    </SessionProvider>,
  );
}

export function renderWithSession(ui: ReactElement, current: CurrentMedia | null = null) {
  return renderWithProviders(<SeedSession current={current}>{ui}</SeedSession>);
}
