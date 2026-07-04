import { useCallback, useEffect, useRef, useState } from "react";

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
  revokeAccessToken,
  startQuickConnect,
} from "../jellyfin/client";
import { useMedia } from "../context/media";
import { useSession } from "../context/session";
import { getOrCreateJellyfinDeviceId } from "../jellyfin/deviceId";
import { errorMessage, log } from "../logger";

const QUICK_CONNECT_POLL_INTERVAL_MS = 2_000;
const QUICK_CONNECT_TIMEOUT_MS = 5 * 60_000;

/** Resolves after `ms`, or immediately once the signal aborts. */
function sleep(ms: number, signal: AbortSignal): Promise<void> {
  return new Promise((resolve) => {
    if (signal.aborted) {
      resolve();
      return;
    }

    const onAbort = () => {
      clearTimeout(timer);
      resolve();
    };
    const timer = setTimeout(() => {
      signal.removeEventListener("abort", onAbort);
      resolve();
    }, ms);

    signal.addEventListener("abort", onAbort, { once: true });
  });
}

export type ServerSetupStatus =
  | "editingServer"
  | "loadingServer"
  | "serverReady"
  | "quickConnectPending"
  | "authenticated"
  | "failed";

export type ConnectedServer = {
  api: JellyfinApi;
  serverInfo: ServerInfo;
  serverUrl: string;
  users: PublicUser[];
};

export type ServerSetupState = {
  connectedServer: ConnectedServer | null;
  message: string | null;
  quickConnectSession: QuickConnectSession | null;
  selectedUser: PublicUser | null;
  serverUrl: string;
  status: ServerSetupStatus;
};

export type ServerSetupActions = {
  cancelQuickConnect: () => void;
  connectToServer: (
    serverUrlOverride?: string,
    options?: { preserveSavedSessions?: boolean },
  ) => Promise<void>;
  editServer: () => void;
  selectUser: (user: PublicUser) => void;
  setServerUrl: (serverUrl: string) => void;
};

export type ServerSetup = {
  actions: ServerSetupActions;
  state: ServerSetupState;
};

type ServerSetupOptions = {
  onAuthenticated?: () => void;
};

export function useServerSetup({
  onAuthenticated,
}: ServerSetupOptions = {}): ServerSetup {
  const { clearCurrent } = useMedia();
  const {
    activateSavedUser,
    clearActiveSession,
    clearAllSessions,
    saveAuthenticatedSession,
    savedUsers,
  } = useSession();
  const [serverUrl, setServerUrl] = useState("");
  const [status, setStatus] = useState<ServerSetupStatus>("editingServer");
  const [connectedServer, setConnectedServer] =
    useState<ConnectedServer | null>(null);
  const [selectedUser, setSelectedUser] = useState<PublicUser | null>(null);
  const [quickConnectSession, setQuickConnectSession] =
    useState<QuickConnectSession | null>(null);
  const [message, setMessage] = useState<string | null>(null);
  const pollAbortRef = useRef<AbortController | null>(null);

  const stopPolling = useCallback(() => {
    pollAbortRef.current?.abort();
    pollAbortRef.current = null;
  }, []);

  const fail = useCallback(
    (nextMessage: string) => {
      stopPolling();
      clearCurrent();
      void clearActiveSession();
      setStatus("failed");
      setMessage(nextMessage);
      log.error("setup.failed", {
        message: nextMessage,
      });
    },
    [clearActiveSession, clearCurrent, stopPolling],
  );

  const runQuickConnectPoll = useCallback(
    async (
      api: JellyfinApi,
      secret: string,
      expectedUser: PublicUser,
      authenticatedServerUrl: string,
      signal: AbortSignal,
    ) => {
      const startedAt = Date.now();

      while (!signal.aborted) {
        await sleep(QUICK_CONNECT_POLL_INTERVAL_MS, signal);

        if (signal.aborted) {
          return;
        }

        if (Date.now() - startedAt >= QUICK_CONNECT_TIMEOUT_MS) {
          log.warn("quick_connect.timeout", {
            userId: expectedUser.Id,
          });
          fail("Quick Connect timed out. Start a new code and try again.");
          return;
        }

        try {
          const quickConnectState = await pollQuickConnect(api, secret);

          if (signal.aborted) {
            return;
          }

          if (!quickConnectState.Authenticated) {
            log.info("quick_connect.poll_pending", {
              userId: expectedUser.Id,
            });
            continue;
          }

          const authResult = await authenticateQuickConnect(api, secret);

          if (signal.aborted) {
            void revokeAccessToken(api, authResult.AccessToken);
            return;
          }

          const authenticatedUser = authResult.User;
          const authenticatedUserId = authenticatedUser?.Id;
          const accessToken = authResult.AccessToken;

          if (!authenticatedUserId || authenticatedUserId !== expectedUser.Id) {
            void revokeAccessToken(api, accessToken);
            clearCurrent();
            void clearActiveSession();
            log.warn("quick_connect.user_mismatch", {
              authenticatedUserId,
              expectedUserId: expectedUser.Id,
            });
            fail(
              `Quick Connect was authorized as ${authenticatedUser?.Name ?? "another user"}, not ${
                expectedUser.Name ?? "the selected user"
              }.`,
            );
            return;
          }

          if (!accessToken) {
            clearAccessToken(api);
            log.error("quick_connect.missing_access_token", {
              userId: authenticatedUserId,
            });
            fail("Jellyfin did not return an access token.");
            return;
          }

          try {
            log.info("quick_connect.authenticated", {
              userId: authenticatedUserId,
            });
            await saveAuthenticatedSession({
              accessToken,
              serverUrl: authenticatedServerUrl,
              user: {
                Id: authenticatedUserId,
                Name: authenticatedUser.Name,
              },
            });
          } catch (error) {
            void revokeAccessToken(api, accessToken);
            log.error("quick_connect.session_save_failed", {
              error: errorMessage(error),
              userId: authenticatedUserId,
            });
            fail(
              errorMessage(
                error,
                "Unable to securely store the Jellyfin session.",
              ),
            );
            return;
          }

          setStatus("authenticated");
          setMessage(null);
          onAuthenticated?.();
          return;
        } catch (error) {
          if (signal.aborted) {
            return;
          }

          log.error("quick_connect.failed", {
            error: errorMessage(error),
            userId: expectedUser.Id,
          });
          fail(errorMessage(error, "Quick Connect failed."));
          return;
        }
      }
    },
    [
      clearCurrent,
      clearActiveSession,
      fail,
      onAuthenticated,
      saveAuthenticatedSession,
    ],
  );

  useEffect(() => stopPolling, [stopPolling]);

  const connectToServer = useCallback(
    async (
      serverUrlOverride?: string,
      options: { preserveSavedSessions?: boolean } = {},
    ) => {
      const nextServerUrl = serverUrlOverride ?? serverUrl;

      stopPolling();
      clearCurrent();
      if (options.preserveSavedSessions) {
        void clearActiveSession();
      } else {
        void clearAllSessions();
      }
      setServerUrl(nextServerUrl);
      setStatus("loadingServer");
      setConnectedServer(null);
      setSelectedUser(null);
      setQuickConnectSession(null);
      setMessage(null);
      log.info("setup.connect_started", {
        preserveSavedSessions: Boolean(options.preserveSavedSessions),
      });

      try {
        const deviceId = await getOrCreateJellyfinDeviceId();
        const api = createJellyfinApi(nextServerUrl, deviceId);
        const [serverInfo, users] = await Promise.all([
          getServerInfo(api),
          getPublicUsers(api),
        ]);

        setConnectedServer({
          api,
          serverInfo,
          serverUrl: nextServerUrl,
          users,
        });
        setStatus("serverReady");
        log.info("setup.connect_succeeded", {
          publicUserCount: users.length,
        });
      } catch (error) {
        log.error("setup.connect_failed", {
          error: errorMessage(error),
        });
        fail(errorMessage(error, "Unable to reach the Jellyfin server."));
      }
    },
    [
      clearActiveSession,
      clearAllSessions,
      clearCurrent,
      fail,
      serverUrl,
      stopPolling,
    ],
  );

  const startQuickConnectForUser = useCallback(
    async (user: PublicUser) => {
      if (!connectedServer) {
        fail("Connect to a Jellyfin server first.");
        return;
      }

      stopPolling();
      setMessage(null);
      log.info("quick_connect.start_requested", {
        userId: user.Id,
      });

      try {
        const session = await startQuickConnect(connectedServer.api);
        const controller = new AbortController();

        pollAbortRef.current = controller;
        setQuickConnectSession(session);
        setStatus("quickConnectPending");
        log.info("quick_connect.started", {
          userId: user.Id,
        });
        void runQuickConnectPoll(
          connectedServer.api,
          session.secret,
          user,
          connectedServer.serverUrl,
          controller.signal,
        );
      } catch (error) {
        log.error("quick_connect.start_failed", {
          error: errorMessage(error),
          userId: user.Id,
        });
        fail(errorMessage(error, "Unable to start Quick Connect."));
      }
    },
    [connectedServer, fail, runQuickConnectPoll, stopPolling],
  );

  const selectUser = useCallback(
    (user: PublicUser) => {
      if (status === "serverReady") {
        setSelectedUser(user);

        if (
          user.Id &&
          savedUsers.some((savedUser) => savedUser.Id === user.Id)
        ) {
          log.info("setup.saved_user_selected", {
            userId: user.Id,
          });
          void activateSavedUser(user.Id)
            .then(() => {
              onAuthenticated?.();
            })
            .catch((error) => {
              log.error("setup.saved_user_activation_failed", {
                error: errorMessage(error),
                userId: user.Id,
              });
              fail(
                errorMessage(
                  error,
                  "Unable to activate the saved Jellyfin session.",
                ),
              );
            });
          return;
        }

        void startQuickConnectForUser(user);
      }
    },
    [
      activateSavedUser,
      fail,
      onAuthenticated,
      savedUsers,
      startQuickConnectForUser,
      status,
    ],
  );

  const cancelQuickConnect = useCallback(() => {
    stopPolling();
    setQuickConnectSession(null);
    setStatus("serverReady");
    setMessage(null);
    log.info("quick_connect.cancelled");
  }, [stopPolling]);

  const editServer = useCallback(() => {
    stopPolling();
    clearCurrent();
    void clearAllSessions();
    setStatus("editingServer");
    setConnectedServer(null);
    setSelectedUser(null);
    setQuickConnectSession(null);
    setMessage(null);
    log.info("setup.change_server");
  }, [clearAllSessions, clearCurrent, stopPolling]);

  return {
    actions: {
      cancelQuickConnect,
      connectToServer,
      editServer,
      selectUser,
      setServerUrl,
    },
    state: {
      connectedServer,
      message,
      quickConnectSession,
      selectedUser,
      serverUrl,
      status,
    },
  };
}
