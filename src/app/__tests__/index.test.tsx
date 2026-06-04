import { beforeEach, expect, it, jest } from '@jest/globals';
import { render, screen, userEvent } from '@testing-library/react-native';

import HomeScreen from '../index';
import { getServerInfo } from '../../jellyfin/client';

jest.mock('../../jellyfin/client', () => ({
  getServerInfo: jest.fn(),
}));

const getServerInfoMock = jest.mocked(getServerInfo);

beforeEach(() => {
  jest.clearAllMocks();
});

it('shows the Jellyfin server details after connecting', async () => {
  getServerInfoMock.mockResolvedValue({
    ServerName: 'Stable Demo',
    Version: '10.11.10',
  });

  render(<HomeScreen />);

  expect(screen.getByText('Connecting to the Jellyfin demo server...')).toBeTruthy();
  expect(await screen.findByText('Connected')).toBeTruthy();
  expect(screen.getByText('Stable Demo')).toBeTruthy();
  expect(screen.getByText('Version 10.11.10')).toBeTruthy();
});

it('shows a retry action after a failed connection and recovers on retry', async () => {
  const user = userEvent.setup();

  getServerInfoMock.mockRejectedValueOnce(new Error('Network down'));
  getServerInfoMock.mockResolvedValueOnce({
    ServerName: 'Recovered Demo',
    Version: '10.11.11',
  });

  render(<HomeScreen />);

  expect(await screen.findByText('Connection failed')).toBeTruthy();
  expect(screen.getByText('Network down')).toBeTruthy();

  await user.press(screen.getByRole('button', { name: 'Retry' }));

  expect(await screen.findByText('Connected')).toBeTruthy();
  expect(screen.getByText('Recovered Demo')).toBeTruthy();
  expect(screen.getByText('Version 10.11.11')).toBeTruthy();
  expect(getServerInfoMock).toHaveBeenCalledTimes(2);
});
