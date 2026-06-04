import { useCallback, useEffect, useRef, useState } from 'react';

import {
  type JellyfinApi,
  type PublicUser,
  type QuickConnectSession,
  type ServerInfo,
  authenticateQuickConnect,
  clearAccessToken,
  createJellyfinApi,
  getPublicUsers,
  getServerInfo,
  pollQuickConnect,
  startQuickConnect,
} from '../jellyfin/client';
import { useSession } from '../session/SessionContext';

const QUICK_CONNECT_POLL_INTERVAL_MS = 2_000;
const QUICK_CONNECT_TIMEOUT_MS = 5 * 60_000;

export type ServerSetupStatus =
  | 'editingServer'
  | 'loadingServer'
  | 'serverReady'
  | 'quickConnectPending'
  | 'authenticated'
  | 'failed';

export type ConnectedServer = {
  api: JellyfinApi;
  serverInfo: ServerInfo;
  users: PublicUser[];
};

export type ServerSetupState = {
  authenticatedUserName: string | null;
  canStartQuickConnect: boolean;
  connectedServer: ConnectedServer | null;
  message: string | null;
  quickConnectSession: QuickConnectSession | null;
  selectedUser: PublicUser | null;
  serverUrl: string;
  status: ServerSetupStatus;
};

export type ServerSetupActions = {
  cancelQuickConnect: () => void;
  connectToServer: (serverUrlOverride?: string) => Promise<void>;
  editServer: () => void;
  selectUser: (user: PublicUser) => void;
  setServerUrl: (serverUrl: string) => void;
  startSelectedUserQuickConnect: () => Promise<void>;
};

export type ServerSetupFlow = {
  actions: ServerSetupActions;
  state: ServerSetupState;
};

export function useServerSetupFlow(): ServerSetupFlow {
  const { clearSession, setSession } = useSession();
  const [serverUrl, setServerUrl] = useState('');
  const [status, setStatus] = useState<ServerSetupStatus>('editingServer');
  const [connectedServer, setConnectedServer] = useState<ConnectedServer | null>(null);
  const [selectedUser, setSelectedUser] = useState<PublicUser | null>(null);
  const [quickConnectSession, setQuickConnectSession] = useState<QuickConnectSession | null>(null);
  const [authenticatedUserName, setAuthenticatedUserName] = useState<string | null>(null);
  const [message, setMessage] = useState<string | null>(null);
  const pollTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const pollRunRef = useRef(0);

  const stopPolling = useCallback(() => {
    pollRunRef.current += 1;

    if (pollTimerRef.current) {
      clearTimeout(pollTimerRef.current);
      pollTimerRef.current = null;
    }
  }, []);

  const fail = useCallback(
    (nextMessage: string) => {
      stopPolling();
      clearSession();
      setStatus('failed');
      setMessage(nextMessage);
    },
    [clearSession, stopPolling],
  );

  const scheduleQuickConnectPoll = useCallback(
    (api: JellyfinApi, secret: string, expectedUser: PublicUser, startedAt: number, runId: number) => {
      pollTimerRef.current = setTimeout(async () => {
        if (pollRunRef.current !== runId) {
          return;
        }

        if (Date.now() - startedAt >= QUICK_CONNECT_TIMEOUT_MS) {
          fail('Quick Connect timed out. Start a new code and try again.');
          return;
        }

        try {
          const quickConnectState = await pollQuickConnect(api, secret);

          if (!quickConnectState.Authenticated) {
            scheduleQuickConnectPoll(api, secret, expectedUser, startedAt, runId);
            return;
          }

          const authResult = await authenticateQuickConnect(api, secret);
          const authenticatedUser = authResult.User;
          const authenticatedUserId = authenticatedUser?.Id;

          if (!authenticatedUserId || authenticatedUserId !== expectedUser.Id) {
            clearAccessToken(api);
            clearSession();
            fail(
              `Quick Connect was authorized as ${authenticatedUser?.Name ?? 'another user'}, not ${
                expectedUser.Name ?? 'the selected user'
              }.`,
            );
            return;
          }

          stopPolling();
          setSession({
            api,
            user: {
              Id: authenticatedUserId,
              Name: authenticatedUser.Name,
            },
          });
          setAuthenticatedUserName(authenticatedUser?.Name ?? expectedUser.Name ?? 'Jellyfin user');
          setStatus('authenticated');
          setMessage(null);
        } catch (error) {
          fail(error instanceof Error ? error.message : 'Quick Connect failed.');
        }
      }, QUICK_CONNECT_POLL_INTERVAL_MS);
    },
    [clearSession, fail, setSession, stopPolling],
  );

  useEffect(() => stopPolling, [stopPolling]);

  const connectToServer = useCallback(async (serverUrlOverride?: string) => {
    const nextServerUrl = serverUrlOverride ?? serverUrl;

    stopPolling();
    clearSession();
    setServerUrl(nextServerUrl);
    setStatus('loadingServer');
    setConnectedServer(null);
    setSelectedUser(null);
    setQuickConnectSession(null);
    setAuthenticatedUserName(null);
    setMessage(null);

    try {
      const api = createJellyfinApi(nextServerUrl);
      const [serverInfo, users] = await Promise.all([getServerInfo(api), getPublicUsers(api)]);

      setConnectedServer({ api, serverInfo, users });
      setStatus('serverReady');
    } catch (error) {
      fail(error instanceof Error ? error.message : 'Unable to reach the Jellyfin server.');
    }
  }, [clearSession, fail, serverUrl, stopPolling]);

  const startQuickConnectForUser = useCallback(async (user: PublicUser) => {
    if (!connectedServer) {
      fail('Connect to a Jellyfin server first.');
      return;
    }

    stopPolling();
    setMessage(null);

    try {
      const session = await startQuickConnect(connectedServer.api);
      const runId = pollRunRef.current + 1;

      pollRunRef.current = runId;
      setQuickConnectSession(session);
      setStatus('quickConnectPending');
      scheduleQuickConnectPoll(connectedServer.api, session.secret, user, Date.now(), runId);
    } catch (error) {
      fail(error instanceof Error ? error.message : 'Unable to start Quick Connect.');
    }
  }, [connectedServer, fail, scheduleQuickConnectPoll, stopPolling]);

  const selectUser = useCallback(
    (user: PublicUser) => {
      if (status === 'serverReady') {
        setSelectedUser(user);
        void startQuickConnectForUser(user);
      }
    },
    [startQuickConnectForUser, status],
  );

  const startSelectedUserQuickConnect = useCallback(async () => {
    if (!selectedUser) {
      setMessage('Select a Jellyfin user first.');
      return;
    }

    await startQuickConnectForUser(selectedUser);
  }, [selectedUser, startQuickConnectForUser]);

  const cancelQuickConnect = useCallback(() => {
    stopPolling();
    setQuickConnectSession(null);
    setStatus('serverReady');
    setMessage(null);
  }, [stopPolling]);

  const editServer = useCallback(() => {
    stopPolling();
    clearSession();
    setStatus('editingServer');
    setConnectedServer(null);
    setSelectedUser(null);
    setQuickConnectSession(null);
    setAuthenticatedUserName(null);
    setMessage(null);
  }, [clearSession, stopPolling]);

  return {
    actions: {
      cancelQuickConnect,
      connectToServer,
      editServer,
      selectUser,
      setServerUrl,
      startSelectedUserQuickConnect,
    },
    state: {
      authenticatedUserName,
      canStartQuickConnect: status === 'serverReady' && Boolean(selectedUser) && Boolean(connectedServer?.users.length),
      connectedServer,
      message,
      quickConnectSession,
      selectedUser,
      serverUrl,
      status,
    },
  };
}
