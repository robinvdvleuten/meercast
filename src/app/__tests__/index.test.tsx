import { afterEach, beforeEach, expect, it, jest } from '@jest/globals';
import { act, render, screen, userEvent } from '@testing-library/react-native';
import { Text } from 'react-native';

import HomeScreen from '../index';
import { SessionProvider, useSession } from '../../session/SessionContext';
import {
  type JellyfinApi,
  authenticateQuickConnect,
  clearAccessToken,
  createJellyfinApi,
  getPublicUsers,
  getServerInfo,
  pollQuickConnect,
  startQuickConnect,
} from '../../jellyfin/client';

jest.mock('../../jellyfin/client', () => ({
  authenticateQuickConnect: jest.fn(),
  clearAccessToken: jest.fn(),
  createJellyfinApi: jest.fn(),
  getPublicUsers: jest.fn(),
  getServerInfo: jest.fn(),
  pollQuickConnect: jest.fn(),
  startQuickConnect: jest.fn(),
}));

const api = { accessToken: '' } as unknown as JellyfinApi;
const createJellyfinApiMock = jest.mocked(createJellyfinApi);
const getServerInfoMock = jest.mocked(getServerInfo);
const getPublicUsersMock = jest.mocked(getPublicUsers);
const startQuickConnectMock = jest.mocked(startQuickConnect);
const pollQuickConnectMock = jest.mocked(pollQuickConnect);
const authenticateQuickConnectMock = jest.mocked(authenticateQuickConnect);
const clearAccessTokenMock = jest.mocked(clearAccessToken);

function SessionProbe() {
  const { session } = useSession();

  return <Text>{session ? `Session: ${session.user.Name ?? session.user.Id}` : 'No session'}</Text>;
}

function renderHomeScreen() {
  return render(
    <SessionProvider>
      <HomeScreen />
      <SessionProbe />
    </SessionProvider>,
  );
}

beforeEach(() => {
  jest.clearAllMocks();

  createJellyfinApiMock.mockReturnValue(api);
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
});

afterEach(() => {
  jest.useRealTimers();
});

it('starts with a blank editable server URL and example placeholder', () => {
  renderHomeScreen();

  const input = screen.getByLabelText('Jellyfin server URL');

  expect(input.props.value).toBe('');
  expect(input.props.placeholder).toBe('http://jellyfin.local:8096');
  expect(input.props.editable).toBe(true);
  expect(input.props.focusable).toBe(true);
  expect(screen.getByRole('button', { name: 'Connect' }).props.focusable).toBe(true);
  expect(screen.getByRole('button', { name: 'Connect' }).props.hasTVPreferredFocus).toBe(true);
});

async function connectToServer(serverUrl = 'http://192.0.2.10:8096', waitForUsers = true) {
  const user = userEvent.setup();

  renderHomeScreen();

  const input = screen.getByLabelText('Jellyfin server URL');
  await user.clear(input);
  await user.type(input, serverUrl);
  await user.press(screen.getByRole('button', { name: 'Connect' }));

  if (waitForUsers) {
    expect(await screen.findByText('Alex')).toBeTruthy();
  }

  return user;
}

it('shows validation when connecting with a blank server URL', async () => {
  const user = userEvent.setup();

  createJellyfinApiMock.mockImplementationOnce(() => {
    throw new Error('Enter a Jellyfin server URL.');
  });

  renderHomeScreen();

  await user.press(screen.getByRole('button', { name: 'Connect' }));

  expect(await screen.findByText('Enter a Jellyfin server URL.')).toBeTruthy();
  expect(createJellyfinApiMock).toHaveBeenCalledWith('');
});

it('loads public users for an edited server URL', async () => {
  await connectToServer();

  expect(createJellyfinApiMock).toHaveBeenCalledWith('http://192.0.2.10:8096');
  expect(getServerInfoMock).toHaveBeenCalledWith(api);
  expect(getPublicUsersMock).toHaveBeenCalledWith(api);
  expect(screen.getByText('Home Jellyfin · 10.11.10')).toBeTruthy();
  expect(screen.getByText('Sam')).toBeTruthy();
  expect(screen.getByRole('button', { name: 'Select Alex' }).props.focusable).toBe(true);
  expect(screen.getByRole('button', { name: 'Select Alex' }).props.hasTVPreferredFocus).toBe(true);
  expect(screen.getByRole('button', { name: 'Select Sam' }).props.focusable).toBe(true);
});

it('keeps native TextInput changes in React state before connecting', async () => {
  const user = userEvent.setup();

  renderHomeScreen();
  const input = screen.getByLabelText('Jellyfin server URL');

  await user.type(input, 'http://jellyfin.local:809');
  expect(screen.getByLabelText('Jellyfin server URL').props.value).toBe('http://jellyfin.local:809');

  await user.type(input, '6');
  expect(screen.getByLabelText('Jellyfin server URL').props.value).toBe('http://jellyfin.local:8096');

  await user.press(screen.getByRole('button', { name: 'Connect' }));

  expect(await screen.findByText('Alex')).toBeTruthy();
  expect(createJellyfinApiMock).toHaveBeenCalledWith('http://jellyfin.local:8096');
});

it('shows an empty state when there are no public users', async () => {
  getPublicUsersMock.mockResolvedValueOnce([]);

  await connectToServer('http://192.0.2.10:8096', false);

  expect(screen.getByText('No public users are available on this server.')).toBeTruthy();
});

it('shows connection failure and lets the user change server', async () => {
  const user = userEvent.setup();

  getServerInfoMock.mockRejectedValueOnce(new Error('Network down'));

  renderHomeScreen();

  await user.press(screen.getByRole('button', { name: 'Connect' }));

  expect(await screen.findByText('Network down')).toBeTruthy();

  await user.press(screen.getByRole('button', { name: 'Change server' }));

  expect(screen.getByRole('button', { name: 'Connect' })).toBeTruthy();
});

it('starts Quick Connect when selecting a user and completes after polling', async () => {
  jest.useFakeTimers();
  const user = userEvent.setup({ advanceTimers: jest.advanceTimersByTime });

  renderHomeScreen();
  await user.press(screen.getByRole('button', { name: 'Connect' }));
  await user.press(await screen.findByText('Alex'));

  expect(await screen.findByText('ABC123')).toBeTruthy();
  expect(screen.getByText('Waiting for authorization...')).toBeTruthy();
  expect(startQuickConnectMock).toHaveBeenCalledWith(api);

  await act(async () => {
    jest.advanceTimersByTime(2_000);
  });

  expect(await screen.findByText('Connected as Alex')).toBeTruthy();
  expect(screen.getByText('Session: Alex')).toBeTruthy();
  expect(pollQuickConnectMock).toHaveBeenCalledWith(api, 'secret-1');
  expect(authenticateQuickConnectMock).toHaveBeenCalledWith(api, 'secret-1');
});

it('clears the session when changing server after authentication', async () => {
  jest.useFakeTimers();
  const user = userEvent.setup({ advanceTimers: jest.advanceTimersByTime });

  renderHomeScreen();
  await user.press(screen.getByRole('button', { name: 'Connect' }));
  await user.press(await screen.findByText('Alex'));

  await act(async () => {
    jest.advanceTimersByTime(2_000);
  });

  expect(await screen.findByText('Session: Alex')).toBeTruthy();

  await user.press(screen.getByRole('button', { name: 'Change server' }));

  expect(screen.getByText('No session')).toBeTruthy();
});

it('cancels Quick Connect polling and returns to the user list', async () => {
  jest.useFakeTimers();
  const user = userEvent.setup({ advanceTimers: jest.advanceTimersByTime });

  pollQuickConnectMock.mockResolvedValue({ Authenticated: false, Secret: 'secret-1' });

  renderHomeScreen();
  await user.press(screen.getByRole('button', { name: 'Connect' }));
  await user.press(await screen.findByText('Alex'));
  expect(await screen.findByRole('button', { name: 'Cancel' })).toHaveProperty('props.focusable', true);
  await user.press(await screen.findByRole('button', { name: 'Cancel' }));

  expect(screen.getByText('Alex')).toBeTruthy();
  expect(screen.queryByText('ABC123')).toBeNull();

  await act(async () => {
    jest.advanceTimersByTime(2_000);
  });

  expect(pollQuickConnectMock).not.toHaveBeenCalled();
});

it('shows a timeout after polling for 5 minutes', async () => {
  jest.useFakeTimers();
  jest.setSystemTime(0);
  const user = userEvent.setup({ advanceTimers: jest.advanceTimersByTime });

  pollQuickConnectMock.mockResolvedValue({ Authenticated: false, Secret: 'secret-1' });

  renderHomeScreen();
  await user.press(screen.getByRole('button', { name: 'Connect' }));
  await user.press(await screen.findByText('Alex'));

  jest.setSystemTime(5 * 60_000);

  await act(async () => {
    jest.advanceTimersByTime(2_000);
  });

  expect(await screen.findByText('Quick Connect timed out. Start a new code and try again.')).toBeTruthy();
});

it('rejects Quick Connect when the authorized user does not match the selected user', async () => {
  jest.useFakeTimers();
  const user = userEvent.setup({ advanceTimers: jest.advanceTimersByTime });

  authenticateQuickConnectMock.mockResolvedValueOnce({
    AccessToken: 'other-token',
    User: { Id: 'user-2', Name: 'Sam' },
  });

  renderHomeScreen();
  await user.press(screen.getByRole('button', { name: 'Connect' }));
  await user.press(await screen.findByText('Alex'));

  await act(async () => {
    jest.advanceTimersByTime(2_000);
  });

  expect(await screen.findByText('Quick Connect was authorized as Sam, not Alex.')).toBeTruthy();
  expect(clearAccessTokenMock).toHaveBeenCalledWith(api);
  expect(screen.getByText('No session')).toBeTruthy();
});

it('shows Quick Connect start errors', async () => {
  const user = await connectToServer();

  startQuickConnectMock.mockRejectedValueOnce(new Error('Quick Connect is not enabled on this server.'));

  await user.press(screen.getByText('Alex'));

  expect(await screen.findByText('Quick Connect is not enabled on this server.')).toBeTruthy();
});
