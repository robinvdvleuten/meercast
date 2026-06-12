import { StatusBar } from "expo-status-bar";
import { Redirect, useRouter } from "expo-router";
import { useCallback, useEffect, useRef, useState } from "react";
import {
  ActivityIndicator,
  Pressable,
  ScrollView,
  Text,
  View,
} from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { ServerUrlInput } from "../components/ServerUrlInput";
import { useSession } from "../context/session";
import { useStyles } from "../styles";
import { avatarColor, avatarInitials, useTheme } from "../theme";
import { useServerSetup } from "../hooks/useServerSetup";

const PREVIEW_ROUTE = "/preview";

export default function HomeScreen() {
  const router = useRouter();
  const styles = useStyles();
  const { colors, space } = useTheme();
  const insets = useSafeAreaInsets();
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
      <View style={[styles.container, styles.scrollContent]}>
        <View style={styles.content}>
          <View style={styles.statusRow}>
            <ActivityIndicator color={colors.accent} />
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
        contentContainerStyle={[
          styles.scrollContent,
          {
            paddingTop: space.xl + insets.top,
            paddingBottom: space.xl + insets.bottom,
          },
        ]}
        keyboardShouldPersistTaps="handled"
      >
        <View style={styles.content}>
          <View style={styles.brandRow}>
            <Text style={styles.title}>Meercast</Text>
            <Text style={styles.subtitle}>
              Connect to your Jellyfin server to start watching.
            </Text>
          </View>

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
              <ActivityIndicator color={colors.accent} />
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
                        style={({ pressed }) => [
                          styles.userRow,
                          isSelected ? styles.selectedUserRow : null,
                          isFocused ? styles.focusedControl : null,
                          pressed ? styles.pressed : null,
                        ]}
                      >
                        <View
                          style={[
                            styles.avatar,
                            { backgroundColor: avatarColor(user.Name) },
                          ]}
                        >
                          <Text style={styles.avatarText}>
                            {avatarInitials(user.Name)}
                          </Text>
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
                        {isSelected ? (
                          <Text style={styles.selectedBadge}>✓</Text>
                        ) : null}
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
                <ActivityIndicator color={colors.accent} />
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
                style={({ pressed }) => [
                  styles.primaryButton,
                  focusedControl === "connect" ? styles.focusedControl : null,
                  pressed ? styles.pressed : null,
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
                style={({ pressed }) => [
                  styles.secondaryButton,
                  focusedControl === "cancel" ? styles.focusedControl : null,
                  pressed ? styles.pressed : null,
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
                style={({ pressed }) => [
                  styles.secondaryButton,
                  focusedControl === "change-server"
                    ? styles.focusedControl
                    : null,
                  pressed ? styles.pressed : null,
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
