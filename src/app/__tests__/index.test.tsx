import { afterEach, beforeEach, expect, it, jest } from "@jest/globals";
import { act, screen, userEvent, waitFor } from "@testing-library/react-native";

import {
  api,
  authenticateQuickConnectMock,
  clearAccessTokenMock,
  createJellyfinApiMock,
  getOrCreateJellyfinDeviceIdMock,
  getPlaybackSourceMock,
  getPublicUsersMock,
  getServerInfoMock,
  MediaProbe,
  mockConsoleError,
  mockConsoleLog,
  mockConsoleWarn,
  mockRouter,
  mockSecureStoreDeleteItemAsync,
  mockSecureStoreGetItemAsync,
  mockSecureStoreIsAvailableAsync,
  mockSecureStoreSetItemAsync,
  persistedSessionStore,
  persistedUserSession,
  pollQuickConnectMock,
  QueueProbe,
  renderWithProviders,
  renderWithSessionRestore,
  resetAppRouteMocks,
  SessionProbe,
  startQuickConnectMock,
  storedLegacyPersistedSession,
  storedPersistedSession,
  TEST_QUEUE_TIMESTAMP,
  TEST_SERVER_URL,
} from "./utils";
import HomeScreen from "../index";

function renderHomeScreen() {
  return renderWithProviders(
    <>
      <HomeScreen />
      <SessionProbe />
      <MediaProbe />
    </>,
  );
}

beforeEach(() => {
  resetAppRouteMocks();
});

afterEach(() => {
  jest.useRealTimers();
});

it("starts with a blank editable server URL and example placeholder", () => {
  renderHomeScreen();

  const input = screen.getByLabelText("Jellyfin server URL");

  expect(input.props.value).toBe("");
  expect(input.props.placeholder).toBe("http://jellyfin.local:8096");
  expect(input.props.editable).toBe(true);
  expect(input.props.focusable).toBe(true);
  expect(screen.getByRole("button", { name: "Connect" }).props.focusable).toBe(
    true,
  );
  expect(
    screen.getByRole("button", { name: "Connect" }).props.hasTVPreferredFocus,
  ).toBe(true);
});

async function connectToServer(
  serverUrl = "http://192.0.2.10:8096",
  waitForUsers = true,
) {
  const user = userEvent.setup();

  renderHomeScreen();

  const input = screen.getByLabelText("Jellyfin server URL");
  await user.clear(input);
  await user.type(input, serverUrl);
  await user.press(screen.getByRole("button", { name: "Connect" }));

  if (waitForUsers) {
    expect(await screen.findByText("Alex")).toBeTruthy();
  }

  return user;
}

it("shows validation when connecting with a blank server URL", async () => {
  const user = userEvent.setup();

  createJellyfinApiMock.mockImplementationOnce(() => {
    throw new Error("Enter a Jellyfin server URL.");
  });

  renderHomeScreen();

  await user.press(screen.getByRole("button", { name: "Connect" }));

  expect(await screen.findByText("Enter a Jellyfin server URL.")).toBeTruthy();
  expect(createJellyfinApiMock).toHaveBeenCalledWith("", "test-device-id");
});

it("loads public users for an edited server URL", async () => {
  await connectToServer();

  expect(createJellyfinApiMock).toHaveBeenCalledWith(
    "http://192.0.2.10:8096",
    "test-device-id",
  );
  expect(getServerInfoMock).toHaveBeenCalledWith(api);
  expect(getPublicUsersMock).toHaveBeenCalledWith(api);
  expect(screen.getByText("Home Jellyfin · 10.11.10")).toBeTruthy();
  expect(screen.getByText("Sam")).toBeTruthy();
  expect(
    screen.getByRole("button", { name: "Select Alex" }).props.focusable,
  ).toBe(true);
  expect(
    screen.getByRole("button", { name: "Select Alex" }).props
      .hasTVPreferredFocus,
  ).toBe(true);
  expect(
    screen.getByRole("button", { name: "Select Sam" }).props.focusable,
  ).toBe(true);
});

it("keeps native TextInput changes in React state before connecting", async () => {
  const user = userEvent.setup();

  renderHomeScreen();
  const input = screen.getByLabelText("Jellyfin server URL");

  await user.type(input, "http://jellyfin.local:809");
  expect(screen.getByLabelText("Jellyfin server URL").props.value).toBe(
    "http://jellyfin.local:809",
  );

  await user.type(input, "6");
  expect(screen.getByLabelText("Jellyfin server URL").props.value).toBe(
    "http://jellyfin.local:8096",
  );

  await user.press(screen.getByRole("button", { name: "Connect" }));

  expect(await screen.findByText("Alex")).toBeTruthy();
  expect(createJellyfinApiMock).toHaveBeenCalledWith(
    "http://jellyfin.local:8096",
    "test-device-id",
  );
});

it("shows an empty state when there are no public users", async () => {
  getPublicUsersMock.mockResolvedValueOnce([]);

  await connectToServer("http://192.0.2.10:8096", false);

  expect(
    screen.getByText("No public users are available on this server."),
  ).toBeTruthy();
});

it("shows connection failure and lets the user change server", async () => {
  const user = userEvent.setup();

  getServerInfoMock.mockRejectedValueOnce(new Error("Network down"));

  renderHomeScreen();

  await user.press(screen.getByRole("button", { name: "Connect" }));

  expect(await screen.findByText("Network down")).toBeTruthy();

  await user.press(screen.getByRole("button", { name: "Change server" }));

  expect(screen.getByRole("button", { name: "Connect" })).toBeTruthy();
});

it("fails setup before public discovery when the stable device id cannot load", async () => {
  const user = userEvent.setup();

  getOrCreateJellyfinDeviceIdMock.mockRejectedValueOnce(
    new Error("Unable to load the Jellyfin device identity."),
  );

  renderHomeScreen();

  await user.press(screen.getByRole("button", { name: "Connect" }));

  expect(
    await screen.findByText("Unable to load the Jellyfin device identity."),
  ).toBeTruthy();
  expect(createJellyfinApiMock).not.toHaveBeenCalled();
  expect(getServerInfoMock).not.toHaveBeenCalled();
  expect(getPublicUsersMock).not.toHaveBeenCalled();
});

it("starts Quick Connect when selecting a user and completes after polling", async () => {
  jest.useFakeTimers();
  const user = userEvent.setup({ advanceTimers: jest.advanceTimersByTime });

  renderHomeScreen();
  await user.press(screen.getByRole("button", { name: "Connect" }));
  await user.press(await screen.findByText("Alex"));

  expect(await screen.findByText("ABC123")).toBeTruthy();
  expect(screen.getByText("Waiting for authorization...")).toBeTruthy();
  expect(startQuickConnectMock).toHaveBeenCalledWith(api);

  await act(async () => {
    jest.advanceTimersByTime(2_000);
  });

  expect(screen.getByText("Session: Alex")).toBeTruthy();
  expect(screen.getByText("No media")).toBeTruthy();
  const [storageKey, storedSession] =
    mockSecureStoreSetItemAsync.mock.calls[
      mockSecureStoreSetItemAsync.mock.calls.length - 1
    ];

  expect(storageKey).toBe("meercast.jellyfin.session");
  expect(JSON.parse(storedSession)).toEqual({
    activeUserId: "user-1",
    schemaVersion: 1,
    serverUrl: "",
    users: {
      "user-1": {
        accessToken: "access-token",
        queue: {
          lastActiveItemId: null,
          lastActiveSeriesId: null,
          lastActiveUpdatedAt: null,
          lastCompletedItemId: null,
          lastCompletedSeriesId: null,
          recentCompletedSeriesIds: null,
          updatedAt: null,
        },
        user: { Id: "user-1", Name: "Alex" },
      },
    },
  });
  expect(mockRouter.replace).toHaveBeenCalledWith("/preview");
  expect(getPlaybackSourceMock).not.toHaveBeenCalled();
  expect(pollQuickConnectMock).toHaveBeenCalledWith(api, "secret-1");
  expect(authenticateQuickConnectMock).toHaveBeenCalledWith(api, "secret-1");
  expect(mockConsoleLog).toHaveBeenCalledWith(
    "[meercast]",
    "quick_connect.authenticated",
    expect.objectContaining({
      userId: "[redacted]",
    }),
  );
  expect(JSON.stringify(mockConsoleLog.mock.calls)).not.toContain(
    "access-token",
  );
  expect(JSON.stringify(mockConsoleLog.mock.calls)).not.toContain("secret-1");
});

it("cancels Quick Connect polling and returns to the user list", async () => {
  jest.useFakeTimers();
  const user = userEvent.setup({ advanceTimers: jest.advanceTimersByTime });

  pollQuickConnectMock.mockResolvedValue({
    Authenticated: false,
    Secret: "secret-1",
  });

  renderHomeScreen();
  await user.press(screen.getByRole("button", { name: "Connect" }));
  await user.press(await screen.findByText("Alex"));
  expect(await screen.findByRole("button", { name: "Cancel" })).toHaveProperty(
    "props.focusable",
    true,
  );
  await user.press(await screen.findByRole("button", { name: "Cancel" }));

  expect(screen.getByText("Alex")).toBeTruthy();
  expect(screen.queryByText("ABC123")).toBeNull();

  await act(async () => {
    jest.advanceTimersByTime(2_000);
  });

  expect(pollQuickConnectMock).not.toHaveBeenCalled();
});

it("shows a timeout after polling for 5 minutes", async () => {
  jest.useFakeTimers();
  jest.setSystemTime(0);
  const user = userEvent.setup({ advanceTimers: jest.advanceTimersByTime });

  pollQuickConnectMock.mockResolvedValue({
    Authenticated: false,
    Secret: "secret-1",
  });

  renderHomeScreen();
  await user.press(screen.getByRole("button", { name: "Connect" }));
  await user.press(await screen.findByText("Alex"));

  jest.setSystemTime(5 * 60_000);

  await act(async () => {
    jest.advanceTimersByTime(2_000);
  });

  expect(
    await screen.findByText(
      "Quick Connect timed out. Start a new code and try again.",
    ),
  ).toBeTruthy();
});

it("rejects Quick Connect when the authorized user does not match the selected user", async () => {
  jest.useFakeTimers();
  const user = userEvent.setup({ advanceTimers: jest.advanceTimersByTime });

  authenticateQuickConnectMock.mockResolvedValueOnce({
    AccessToken: "other-token",
    User: { Id: "user-2", Name: "Sam" },
  });

  renderHomeScreen();
  await user.press(screen.getByRole("button", { name: "Connect" }));
  await user.press(await screen.findByText("Alex"));

  await act(async () => {
    jest.advanceTimersByTime(2_000);
  });

  expect(
    await screen.findByText("Quick Connect was authorized as Sam, not Alex."),
  ).toBeTruthy();
  expect(clearAccessTokenMock).toHaveBeenCalledWith(api);
  expect(mockSecureStoreDeleteItemAsync).toHaveBeenCalledWith(
    "meercast.jellyfin.session",
  );
  expect(screen.getByText("No session")).toBeTruthy();
  expect(mockConsoleWarn).toHaveBeenCalledWith(
    "[meercast]",
    "quick_connect.user_mismatch",
    expect.objectContaining({
      authenticatedUserId: "[redacted]",
      expectedUserId: "[redacted]",
    }),
  );
});

it("restores a saved session and redirects to preview", async () => {
  mockSecureStoreGetItemAsync.mockResolvedValueOnce(
    storedPersistedSession({
      users: {
        "user-1": persistedUserSession({
          queue: {
            lastCompletedItemId: "item-previous",
            lastCompletedSeriesId: "show-previous",
            updatedAt: TEST_QUEUE_TIMESTAMP,
          },
        }),
      },
    }),
  );

  renderWithSessionRestore(
    <>
      <HomeScreen />
      <QueueProbe />
      <SessionProbe />
    </>,
  );

  expect(await screen.findByText("Session: Alex")).toBeTruthy();
  expect(screen.getByText("Queue: show-previous")).toBeTruthy();

  await waitFor(() => {
    expect(mockRouter.replace).toHaveBeenCalledWith("/preview");
  });
  expect(createJellyfinApiMock).toHaveBeenCalledWith(
    TEST_SERVER_URL,
    "test-device-id",
  );
  expect(api.accessToken).toBe("stored-token");
  expect(mockConsoleLog).toHaveBeenCalledWith(
    "[meercast]",
    "session.restore_active_user",
    expect.objectContaining({
      savedUserCount: 1,
      userId: "[redacted]",
    }),
  );
});

it("migrates a legacy saved session and resets stale queue suggestions", async () => {
  mockSecureStoreGetItemAsync.mockResolvedValueOnce(
    storedLegacyPersistedSession({
      users: {
        "user-1": persistedUserSession({
          queue: {
            lastActiveItemId: "item-active",
            lastActiveSeriesId: "show-active",
            lastActiveUpdatedAt: TEST_QUEUE_TIMESTAMP,
            lastCompletedItemId: "item-previous",
            lastCompletedSeriesId: "show-previous",
            recentCompletedSeriesIds: ["show-active", "show-previous"],
            updatedAt: TEST_QUEUE_TIMESTAMP,
          },
        }),
        "user-2": persistedUserSession({
          accessToken: "sam-token",
          queue: {
            lastCompletedItemId: "sam-item",
            lastCompletedSeriesId: "sam-show",
            recentCompletedSeriesIds: ["sam-show"],
            updatedAt: TEST_QUEUE_TIMESTAMP,
          },
          user: { Id: "user-2", Name: "Sam" },
        }),
      },
    }),
  );

  renderWithSessionRestore(
    <>
      <HomeScreen />
      <QueueProbe />
      <SessionProbe />
    </>,
  );

  expect(await screen.findByText("Session: Alex")).toBeTruthy();
  expect(screen.getByText("Queue: No completed series")).toBeTruthy();
  await waitFor(() => {
    expect(mockRouter.replace).toHaveBeenCalledWith("/preview");
  });

  const [storageKey, migratedSession] =
    mockSecureStoreSetItemAsync.mock.calls[
      mockSecureStoreSetItemAsync.mock.calls.length - 1
    ];
  const migratedStore = JSON.parse(migratedSession);

  expect(storageKey).toBe("meercast.jellyfin.session");
  expect(migratedStore).toEqual(
    persistedSessionStore({
      users: {
        "user-1": persistedUserSession(),
        "user-2": persistedUserSession({
          accessToken: "sam-token",
          user: { Id: "user-2", Name: "Sam" },
        }),
      },
    }),
  );
  expect(api.accessToken).toBe("stored-token");
  expect(mockConsoleLog).toHaveBeenCalledWith(
    "[meercast]",
    "session.store_migrated",
    expect.objectContaining({
      fromVersion: 0,
      savedUserCount: 2,
      toVersion: 1,
    }),
  );
});

it("preserves current-version queue context without migration", async () => {
  mockSecureStoreGetItemAsync.mockResolvedValueOnce(
    storedPersistedSession({
      users: {
        "user-1": persistedUserSession({
          queue: {
            lastCompletedItemId: "item-previous",
            lastCompletedSeriesId: "show-previous",
            updatedAt: TEST_QUEUE_TIMESTAMP,
          },
        }),
      },
    }),
  );

  renderWithSessionRestore(
    <>
      <HomeScreen />
      <QueueProbe />
      <SessionProbe />
    </>,
  );

  expect(await screen.findByText("Session: Alex")).toBeTruthy();
  expect(screen.getByText("Queue: show-previous")).toBeTruthy();
  expect(mockSecureStoreSetItemAsync).not.toHaveBeenCalled();
});

it("reconnects to a saved server and marks saved users", async () => {
  mockSecureStoreGetItemAsync.mockResolvedValueOnce(
    storedPersistedSession({
      activeUserId: null,
    }),
  );

  renderWithSessionRestore(<HomeScreen />);

  expect(await screen.findByText("Alex")).toBeTruthy();
  expect(screen.getByText("Saved session")).toBeTruthy();
  expect(screen.getByText("Requires Quick Connect once")).toBeTruthy();
  expect(createJellyfinApiMock).toHaveBeenCalledWith(
    TEST_SERVER_URL,
    "test-device-id",
  );
});

it("activates a saved user without Quick Connect", async () => {
  const user = userEvent.setup();

  mockSecureStoreGetItemAsync.mockResolvedValueOnce(
    storedPersistedSession({
      activeUserId: null,
      users: {
        "user-1": persistedUserSession({
          queue: {
            lastCompletedItemId: "item-previous",
            lastCompletedSeriesId: "show-previous",
            updatedAt: TEST_QUEUE_TIMESTAMP,
          },
        }),
      },
    }),
  );

  renderWithSessionRestore(
    <>
      <HomeScreen />
      <QueueProbe />
      <SessionProbe />
    </>,
  );

  await user.press(await screen.findByText("Alex"));

  expect(startQuickConnectMock).not.toHaveBeenCalled();
  expect(screen.getByText("Session: Alex")).toBeTruthy();
  expect(screen.getByText("Queue: show-previous")).toBeTruthy();
  expect(mockRouter.replace).toHaveBeenCalledWith("/preview");
  expect(mockSecureStoreSetItemAsync).toHaveBeenLastCalledWith(
    "meercast.jellyfin.session",
    expect.stringContaining('"activeUserId":"user-1"'),
  );
});

it("starts Quick Connect for unsaved users on a saved server", async () => {
  const user = userEvent.setup();

  mockSecureStoreGetItemAsync.mockResolvedValueOnce(
    storedPersistedSession({
      activeUserId: null,
    }),
  );

  renderWithSessionRestore(<HomeScreen />);

  await user.press(await screen.findByText("Sam"));

  expect(startQuickConnectMock).toHaveBeenCalledWith(api);
  expect(await screen.findByText("ABC123")).toBeTruthy();
});

it("adds a Quick Connect user without deleting existing saved users", async () => {
  jest.useFakeTimers();
  const user = userEvent.setup({ advanceTimers: jest.advanceTimersByTime });

  mockSecureStoreGetItemAsync.mockResolvedValueOnce(
    storedPersistedSession({
      activeUserId: null,
      users: {
        "user-2": persistedUserSession({
          accessToken: "sam-token",
          queue: {
            lastCompletedItemId: "sam-item",
            lastCompletedSeriesId: "sam-show",
            updatedAt: TEST_QUEUE_TIMESTAMP,
          },
          user: { Id: "user-2", Name: "Sam" },
        }),
      },
    }),
  );

  renderWithSessionRestore(<HomeScreen />);

  await user.press(await screen.findByText("Alex"));

  await act(async () => {
    jest.advanceTimersByTime(2_000);
  });

  const [storageKey, storedSession] =
    mockSecureStoreSetItemAsync.mock.calls[
      mockSecureStoreSetItemAsync.mock.calls.length - 1
    ];

  expect(storageKey).toBe("meercast.jellyfin.session");
  expect(JSON.parse(storedSession)).toEqual(
    persistedSessionStore({
      activeUserId: "user-1",
      users: {
        "user-2": persistedUserSession({
          accessToken: "sam-token",
          queue: {
            lastCompletedItemId: "sam-item",
            lastCompletedSeriesId: "sam-show",
            updatedAt: TEST_QUEUE_TIMESTAMP,
          },
          user: { Id: "user-2", Name: "Sam" },
        }),
        "user-1": persistedUserSession({
          accessToken: "access-token",
        }),
      },
    }),
  );
});

it("shows an auth error when secure session storage is unavailable", async () => {
  mockSecureStoreIsAvailableAsync.mockResolvedValueOnce(false);

  renderWithSessionRestore(<HomeScreen />);

  expect(
    await screen.findByText(
      "Secure session storage is not available on this device.",
    ),
  ).toBeTruthy();
  expect(screen.getByText("Meercast")).toBeTruthy();
});

it("fails Quick Connect visibly when secure session storage cannot be written", async () => {
  jest.useFakeTimers();
  const user = userEvent.setup({ advanceTimers: jest.advanceTimersByTime });

  mockSecureStoreSetItemAsync.mockRejectedValueOnce(
    new Error("Keychain write failed"),
  );

  renderHomeScreen();
  await user.press(screen.getByRole("button", { name: "Connect" }));
  await user.press(await screen.findByText("Alex"));

  await act(async () => {
    jest.advanceTimersByTime(2_000);
  });

  expect(
    await screen.findByText("Unable to securely store the Jellyfin session."),
  ).toBeTruthy();
  expect(clearAccessTokenMock).toHaveBeenCalledWith(api);
  expect(mockRouter.replace).not.toHaveBeenCalledWith("/preview");
  expect(screen.getByText("No session")).toBeTruthy();
});

it("clears invalid stored session data without migration", async () => {
  mockSecureStoreGetItemAsync.mockResolvedValueOnce(
    JSON.stringify({
      accessToken: "old-token",
      queue: {
        lastCompletedItemId: null,
        lastCompletedSeriesId: null,
        updatedAt: null,
      },
      serverUrl: "http://jellyfin.local:8096",
      user: { Id: "user-1", Name: "Alex" },
    }),
  );

  renderWithSessionRestore(
    <>
      <HomeScreen />
      <SessionProbe />
    </>,
  );

  await waitFor(() => {
    expect(mockSecureStoreDeleteItemAsync).toHaveBeenCalledWith(
      "meercast.jellyfin.session",
    );
  });
  expect(screen.getByText("No session")).toBeTruthy();
  expect(mockRouter.replace).not.toHaveBeenCalledWith("/preview");
});

it("clears the stored session when changing server", async () => {
  const user = await connectToServer();

  mockSecureStoreDeleteItemAsync.mockClear();
  await user.press(screen.getByRole("button", { name: "Change server" }));

  expect(mockSecureStoreDeleteItemAsync).toHaveBeenCalledWith(
    "meercast.jellyfin.session",
  );
});

it("shows Quick Connect start errors", async () => {
  const user = await connectToServer();

  startQuickConnectMock.mockRejectedValueOnce(
    new Error("Quick Connect is not enabled on this server."),
  );

  await user.press(screen.getByText("Alex"));

  expect(
    await screen.findByText("Quick Connect is not enabled on this server."),
  ).toBeTruthy();
});

it("fails Quick Connect when Jellyfin returns no access token", async () => {
  jest.useFakeTimers();
  const user = userEvent.setup({ advanceTimers: jest.advanceTimersByTime });

  authenticateQuickConnectMock.mockResolvedValueOnce({
    AccessToken: undefined,
    User: { Id: "user-1", Name: "Alex" },
  });

  renderHomeScreen();
  await user.press(screen.getByRole("button", { name: "Connect" }));
  await user.press(await screen.findByText("Alex"));

  await act(async () => {
    jest.advanceTimersByTime(2_000);
  });

  expect(
    await screen.findByText("Jellyfin did not return an access token."),
  ).toBeTruthy();
  expect(clearAccessTokenMock).toHaveBeenCalledWith(api);
  expect(mockRouter.replace).not.toHaveBeenCalledWith("/preview");
  expect(mockConsoleError).toHaveBeenCalledWith(
    "[meercast]",
    "quick_connect.missing_access_token",
    expect.objectContaining({ userId: "[redacted]" }),
  );
});

it("surfaces a saved-user activation failure", async () => {
  const user = userEvent.setup();

  mockSecureStoreGetItemAsync.mockResolvedValueOnce(
    storedPersistedSession({
      activeUserId: null,
    }),
  );
  mockSecureStoreSetItemAsync
    .mockResolvedValueOnce(undefined)
    .mockRejectedValueOnce(new Error("Keychain write failed"));

  renderWithSessionRestore(
    <>
      <HomeScreen />
      <SessionProbe />
    </>,
  );

  await user.press(await screen.findByText("Alex"));

  expect(
    await screen.findByText("Unable to securely store the Jellyfin session."),
  ).toBeTruthy();
  expect(screen.getByText("No session")).toBeTruthy();
  expect(mockRouter.replace).not.toHaveBeenCalledWith("/preview");
  expect(mockConsoleError).toHaveBeenCalledWith(
    "[meercast]",
    "setup.saved_user_activation_failed",
    expect.objectContaining({ userId: "[redacted]" }),
  );
});

it("clears a stored session with an unsupported future schema version", async () => {
  mockSecureStoreGetItemAsync.mockResolvedValueOnce(
    storedPersistedSession({ schemaVersion: 2 }),
  );

  renderWithSessionRestore(
    <>
      <HomeScreen />
      <SessionProbe />
    </>,
  );

  await waitFor(() => {
    expect(mockSecureStoreDeleteItemAsync).toHaveBeenCalledWith(
      "meercast.jellyfin.session",
    );
  });
  expect(screen.getByText("No session")).toBeTruthy();
  expect(mockRouter.replace).not.toHaveBeenCalledWith("/preview");
  expect(mockConsoleWarn).toHaveBeenCalledWith(
    "[meercast]",
    "session.restore_invalid_store_deleted",
  );
});

it("clears a stored session whose user map key does not match the user id", async () => {
  mockSecureStoreGetItemAsync.mockResolvedValueOnce(
    JSON.stringify({
      activeUserId: "user-1",
      serverUrl: "http://jellyfin.local:8096",
      users: {
        "user-1": {
          accessToken: "stored-token",
          queue: {
            lastCompletedItemId: null,
            lastCompletedSeriesId: null,
            updatedAt: null,
          },
          user: { Id: "user-2", Name: "Mismatch" },
        },
      },
    }),
  );

  renderWithSessionRestore(
    <>
      <HomeScreen />
      <SessionProbe />
    </>,
  );

  await waitFor(() => {
    expect(mockSecureStoreDeleteItemAsync).toHaveBeenCalledWith(
      "meercast.jellyfin.session",
    );
  });
  expect(screen.getByText("No session")).toBeTruthy();
  expect(mockRouter.replace).not.toHaveBeenCalledWith("/preview");
  expect(mockConsoleWarn).toHaveBeenCalledWith(
    "[meercast]",
    "session.restore_invalid_store_deleted",
  );
});

it("clears a corrupted stored session payload on restore", async () => {
  mockSecureStoreGetItemAsync.mockResolvedValueOnce("{not json");

  renderWithSessionRestore(
    <>
      <HomeScreen />
      <SessionProbe />
    </>,
  );

  await waitFor(() => {
    expect(mockSecureStoreDeleteItemAsync).toHaveBeenCalledWith(
      "meercast.jellyfin.session",
    );
  });
  expect(screen.getByText("No session")).toBeTruthy();
  expect(mockRouter.replace).not.toHaveBeenCalledWith("/preview");
  expect(mockConsoleWarn).toHaveBeenCalledWith(
    "[meercast]",
    "session.restore_invalid_json_deleted",
  );
});
