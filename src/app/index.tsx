import { StatusBar } from "expo-status-bar";
import { type Href, Redirect, useRouter } from "expo-router";
import { useCallback, useEffect, useRef, useState } from "react";
import {
  ActivityIndicator,
  Pressable,
  ScrollView,
  Text,
  View,
} from "react-native";

import { ServerUrlInput } from "../components/ServerUrlInput";
import { useSession } from "../context/session";
import { styles } from "../styles";
import { useServerSetup } from "../hooks/useServerSetup";

const PREVIEW_ROUTE = "/preview" as Href;

export default function HomeScreen() {
  const router = useRouter();
  const {
    restoreError,
    savedServerUrl,
    savedUsers,
    session,
    status: sessionStatus,
  } = useSession();
  const showPreview = useCallback(() => {
    router.replace(PREVIEW_ROUTE);
  }, [router]);
  const { actions, state } = useServerSetup({
    onAuthenticated: showPreview,
  });
  const { connectToServer: connectToServerAction } = actions;
  const [focusedControl, setFocusedControl] = useState<string | null>(null);
  const canEditServer =
    state.status === "editingServer" || state.status === "failed";
  const serverUrlDraftRef = useRef(state.serverUrl);
  const hasReconnectedSavedServerRef = useRef(false);
  const updateServerUrlDraft = useCallback((serverUrl: string) => {
    serverUrlDraftRef.current = serverUrl;
  }, []);
  const connectToServer = useCallback(() => {
    void connectToServerAction(serverUrlDraftRef.current);
  }, [connectToServerAction]);

  useEffect(() => {
    if (
      sessionStatus !== "ready" ||
      session ||
      !savedServerUrl ||
      hasReconnectedSavedServerRef.current
    ) {
      return;
    }

    hasReconnectedSavedServerRef.current = true;
    serverUrlDraftRef.current = savedServerUrl;
    void connectToServerAction(savedServerUrl, {
      preserveSavedSessions: true,
    });
  }, [connectToServerAction, savedServerUrl, session, sessionStatus]);

  if (sessionStatus === "loading") {
    return (
      <View style={styles.container}>
        <View style={styles.content}>
          <View style={styles.statusRow}>
            <ActivityIndicator color="#ffffff" />
            <Text style={styles.mutedText}>Restoring Jellyfin session...</Text>
          </View>
        </View>
        <StatusBar style="light" />
      </View>
    );
  }

  if (session) {
    return <Redirect href={PREVIEW_ROUTE} />;
  }

  return (
    <View style={styles.container}>
      <ScrollView
        contentContainerStyle={styles.scrollContent}
        keyboardShouldPersistTaps="handled"
      >
        <View style={styles.content}>
          <Text style={styles.title}>Meercast</Text>

          <View style={styles.section}>
            <Text style={styles.label}>Jellyfin server</Text>
            <ServerUrlInput
              canEdit={canEditServer}
              onCommit={actions.setServerUrl}
              onDraftChange={updateServerUrlDraft}
              serverUrl={state.serverUrl}
            />
          </View>

          {state.status === "loadingServer" ? (
            <View style={styles.statusRow}>
              <ActivityIndicator color="#ffffff" />
              <Text style={styles.mutedText}>
                Loading server and public users...
              </Text>
            </View>
          ) : null}

          {state.connectedServer ? (
            <View style={styles.section}>
              <Text style={styles.label}>Jellyfin users</Text>
              <Text style={styles.serverDetails}>
                {state.connectedServer.serverInfo.ServerName ??
                  "Jellyfin server"}
                {state.connectedServer.serverInfo.Version
                  ? ` · ${state.connectedServer.serverInfo.Version}`
                  : ""}
              </Text>

              {state.connectedServer.users.length ? (
                <View style={styles.userList}>
                  {state.connectedServer.users.map((user, index) => {
                    const isSelected = state.selectedUser?.Id === user.Id;
                    const focusId = `user-${user.Id ?? user.Name ?? index}`;
                    const isFocused = focusedControl === focusId;
                    const isSavedUser = savedUsers.some(
                      (savedUser) => savedUser.Id === user.Id,
                    );

                    return (
                      <Pressable
                        accessibilityLabel={`Select ${user.Name ?? "Jellyfin user"}`}
                        accessibilityRole="button"
                        accessibilityState={{ selected: isSelected }}
                        focusable={state.status === "serverReady"}
                        hasTVPreferredFocus={
                          state.status === "serverReady" && index === 0
                        }
                        key={user.Id ?? user.Name}
                        onBlur={() => {
                          setFocusedControl((currentFocus) =>
                            currentFocus === focusId ? null : currentFocus,
                          );
                        }}
                        onFocus={() => {
                          setFocusedControl(focusId);
                        }}
                        onPress={() => {
                          actions.selectUser(user);
                        }}
                        style={[
                          styles.userRow,
                          isSelected ? styles.selectedUserRow : null,
                          isFocused ? styles.focusedControl : null,
                        ]}
                      >
                        <View style={styles.avatar}>
                          <Text style={styles.avatarText}>◎</Text>
                        </View>
                        <View style={styles.userText}>
                          <Text style={styles.userName}>
                            {user.Name ?? "Unnamed user"}
                          </Text>
                          <Text style={styles.userMeta}>
                            {isSavedUser
                              ? "Saved session"
                              : "Requires Quick Connect once"}
                          </Text>
                        </View>
                      </Pressable>
                    );
                  })}
                </View>
              ) : (
                <Text style={styles.mutedText}>
                  No public users are available on this server.
                </Text>
              )}
            </View>
          ) : null}

          {state.status === "quickConnectPending" &&
          state.quickConnectSession &&
          state.selectedUser ? (
            <View style={styles.quickConnectPanel}>
              <Text style={styles.label}>Quick Connect code</Text>
              <Text style={styles.quickConnectCode}>
                {state.quickConnectSession.code}
              </Text>
              <Text style={styles.mutedText}>
                Authorize this code in Jellyfin for{" "}
                {state.selectedUser.Name ?? "the selected user"}.
              </Text>
              <View style={styles.statusRow}>
                <ActivityIndicator color="#ffffff" />
                <Text style={styles.mutedText}>
                  Waiting for authorization...
                </Text>
              </View>
            </View>
          ) : null}

          {restoreError && !state.message ? (
            <Text style={styles.errorText}>{restoreError}</Text>
          ) : null}

          {state.message ? (
            <Text
              style={
                state.status === "failed"
                  ? styles.errorText
                  : styles.messageText
              }
            >
              {state.message}
            </Text>
          ) : null}

          <View style={styles.actions}>
            {state.status === "editingServer" || state.status === "failed" ? (
              <Pressable
                accessibilityRole="button"
                focusable
                hasTVPreferredFocus
                onBlur={() => {
                  setFocusedControl((currentFocus) =>
                    currentFocus === "connect" ? null : currentFocus,
                  );
                }}
                onFocus={() => {
                  setFocusedControl("connect");
                }}
                onPress={connectToServer}
                style={[
                  styles.primaryButton,
                  focusedControl === "connect" ? styles.focusedControl : null,
                ]}
              >
                <Text style={styles.primaryButtonText}>Connect</Text>
              </Pressable>
            ) : null}

            {state.status === "quickConnectPending" ? (
              <Pressable
                accessibilityRole="button"
                focusable
                hasTVPreferredFocus
                onBlur={() => {
                  setFocusedControl((currentFocus) =>
                    currentFocus === "cancel" ? null : currentFocus,
                  );
                }}
                onFocus={() => {
                  setFocusedControl("cancel");
                }}
                onPress={actions.cancelQuickConnect}
                style={[
                  styles.secondaryButton,
                  focusedControl === "cancel" ? styles.focusedControl : null,
                ]}
              >
                <Text style={styles.secondaryButtonText}>Cancel</Text>
              </Pressable>
            ) : null}

            {state.status === "serverReady" ||
            state.status === "authenticated" ||
            state.status === "failed" ? (
              <Pressable
                accessibilityRole="button"
                focusable
                onBlur={() => {
                  setFocusedControl((currentFocus) =>
                    currentFocus === "change-server" ? null : currentFocus,
                  );
                }}
                onFocus={() => {
                  setFocusedControl("change-server");
                }}
                onPress={actions.editServer}
                style={[
                  styles.secondaryButton,
                  focusedControl === "change-server"
                    ? styles.focusedControl
                    : null,
                ]}
              >
                <Text style={styles.secondaryButtonText}>Change server</Text>
              </Pressable>
            ) : null}
          </View>
        </View>
      </ScrollView>
      <StatusBar style="light" />
    </View>
  );
}
