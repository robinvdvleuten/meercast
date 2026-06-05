import { StatusBar } from 'expo-status-bar';
import { useVideoPlayer, VideoView } from 'expo-video';
import { memo, useCallback, useEffect, useRef, useState } from 'react';
import {
  ActivityIndicator,
  Pressable,
  ScrollView,
  StyleSheet,
  Text,
  TextInput,
  View,
} from 'react-native';

import { useServerSetupFlow } from '../hooks/useServerSetupFlow';
import { findFirstTaggedVideo, getPlaybackSource, type PlaybackSource } from '../jellyfin/client';
import { useSession } from '../session/SessionContext';

type ServerUrlInputProps = {
  canEdit: boolean;
  onCommit: (serverUrl: string) => void;
  onDraftChange: (serverUrl: string) => void;
  serverUrl: string;
};

const ServerUrlInput = memo(function ServerUrlInput({
  canEdit,
  onCommit,
  onDraftChange,
  serverUrl,
}: ServerUrlInputProps) {
  const [draftServerUrl, setDraftServerUrl] = useState(serverUrl);

  useEffect(() => {
    setDraftServerUrl(serverUrl);
    onDraftChange(serverUrl);
  }, [onDraftChange, serverUrl]);

  const commitDraft = useCallback(() => {
    onCommit(draftServerUrl);
  }, [draftServerUrl, onCommit]);

  const updateDraft = useCallback(
    (nextServerUrl: string) => {
      setDraftServerUrl(nextServerUrl);
      onDraftChange(nextServerUrl);
    },
    [onDraftChange],
  );

  return (
    <TextInput
      accessibilityLabel="Jellyfin server URL"
      autoCapitalize="none"
      autoComplete="url"
      autoCorrect={false}
      editable={canEdit}
      focusable={canEdit}
      keyboardType="url"
      onChangeText={updateDraft}
      onEndEditing={commitDraft}
      onSubmitEditing={commitDraft}
      placeholder="http://jellyfin.local:8096"
      placeholderTextColor="#737373"
      selectionColor="#0a84ff"
      style={styles.input}
      textContentType="URL"
      value={draftServerUrl}
    />
  );
});

type MeercastPlaybackState =
  | { status: 'loading' }
  | { message: string; status: 'failed' }
  | { source: PlaybackSource; status: 'found' }
  | { source: PlaybackSource; status: 'playing' };

function MeercastVideoPlayer({ source }: { source: PlaybackSource }) {
  const player = useVideoPlayer(
    {
      metadata: {
        title: source.title,
      },
      uri: source.uri,
    },
    (nextPlayer) => {
      nextPlayer.play();
    },
  );

  return (
    <VideoView
      accessibilityLabel={`Playing ${source.title}`}
      contentFit="contain"
      nativeControls
      player={player}
      style={styles.videoPlayer}
    />
  );
}

function MeercastPlayback() {
  const { session } = useSession();
  const [focusedControl, setFocusedControl] = useState<string | null>(null);
  const [playbackState, setPlaybackState] = useState<MeercastPlaybackState>({ status: 'loading' });

  useEffect(() => {
    let isCurrent = true;

    async function loadMeercastVideo() {
      if (!session) {
        return;
      }

      setPlaybackState({ status: 'loading' });

      try {
        const item = await findFirstTaggedVideo(session.api, session.user.Id);
        const source = await getPlaybackSource(session.api, item, session.user.Id);

        if (isCurrent) {
          setPlaybackState({ source, status: 'found' });
        }
      } catch (error) {
        if (isCurrent) {
          setPlaybackState({
            message: error instanceof Error ? error.message : 'Unable to load the meercast video.',
            status: 'failed',
          });
        }
      }
    }

    void loadMeercastVideo();

    return () => {
      isCurrent = false;
    };
  }, [session]);

  if (!session) {
    return null;
  }

  if (playbackState.status === 'loading') {
    return (
      <View style={styles.statusRow}>
        <ActivityIndicator color="#ffffff" />
        <Text style={styles.mutedText}>Loading meercast video...</Text>
      </View>
    );
  }

  if (playbackState.status === 'failed') {
    return <Text style={styles.errorText}>{playbackState.message}</Text>;
  }

  return (
    <View style={styles.playbackPanel}>
      <Text style={styles.label}>Meercast video</Text>
      <Text style={styles.videoTitle}>{playbackState.source.title}</Text>
      {playbackState.status === 'playing' ? <MeercastVideoPlayer source={playbackState.source} /> : null}
      {playbackState.status === 'found' ? (
        <Pressable
          accessibilityRole="button"
          focusable
          hasTVPreferredFocus
          onBlur={() => {
            setFocusedControl((currentFocus) => (currentFocus === 'play-meercast' ? null : currentFocus));
          }}
          onFocus={() => {
            setFocusedControl('play-meercast');
          }}
          onPress={() => {
            setPlaybackState({ source: playbackState.source, status: 'playing' });
          }}
          style={[styles.primaryButton, focusedControl === 'play-meercast' ? styles.focusedControl : null]}
        >
          <Text style={styles.primaryButtonText}>Play</Text>
        </Pressable>
      ) : null}
    </View>
  );
}

export default function HomeScreen() {
  const { actions, state } = useServerSetupFlow();
  const { session } = useSession();
  const [focusedControl, setFocusedControl] = useState<string | null>(null);
  const canEditServer = state.status === 'editingServer' || state.status === 'failed';
  const serverUrlDraftRef = useRef(state.serverUrl);
  const updateServerUrlDraft = useCallback((serverUrl: string) => {
    serverUrlDraftRef.current = serverUrl;
  }, []);
  const connectToServer = useCallback(() => {
    void actions.connectToServer(serverUrlDraftRef.current);
  }, [actions]);

  return (
    <View style={styles.container}>
      <ScrollView contentContainerStyle={styles.scrollContent} keyboardShouldPersistTaps="handled">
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

          {state.status === 'loadingServer' ? (
            <View style={styles.statusRow}>
              <ActivityIndicator color="#ffffff" />
              <Text style={styles.mutedText}>Loading server and public users...</Text>
            </View>
          ) : null}

          {state.connectedServer ? (
            <View style={styles.section}>
              <Text style={styles.label}>Jellyfin users</Text>
              <Text style={styles.serverDetails}>
                {state.connectedServer.serverInfo.ServerName ?? 'Jellyfin server'}
                {state.connectedServer.serverInfo.Version ? ` · ${state.connectedServer.serverInfo.Version}` : ''}
              </Text>

              {state.connectedServer.users.length ? (
                <View style={styles.userList}>
                  {state.connectedServer.users.map((user, index) => {
                    const isSelected = state.selectedUser?.Id === user.Id;
                    const focusId = `user-${user.Id ?? user.Name ?? index}`;
                    const isFocused = focusedControl === focusId;

                    return (
                      <Pressable
                        accessibilityLabel={`Select ${user.Name ?? 'Jellyfin user'}`}
                        accessibilityRole="button"
                        accessibilityState={{ selected: isSelected }}
                        focusable={state.status === 'serverReady'}
                        hasTVPreferredFocus={state.status === 'serverReady' && index === 0}
                        key={user.Id ?? user.Name}
                        onBlur={() => {
                          setFocusedControl((currentFocus) => (currentFocus === focusId ? null : currentFocus));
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
                          <Text style={styles.userName}>{user.Name ?? 'Unnamed user'}</Text>
                          <Text style={styles.userMeta}>Requires Quick Connect once</Text>
                        </View>
                      </Pressable>
                    );
                  })}
                </View>
              ) : (
                <Text style={styles.mutedText}>No public users are available on this server.</Text>
              )}
            </View>
          ) : null}

          {state.status === 'quickConnectPending' && state.quickConnectSession && state.selectedUser ? (
            <View style={styles.quickConnectPanel}>
              <Text style={styles.label}>Quick Connect code</Text>
              <Text style={styles.quickConnectCode}>{state.quickConnectSession.code}</Text>
              <Text style={styles.mutedText}>
                Authorize this code in Jellyfin for {state.selectedUser.Name ?? 'the selected user'}.
              </Text>
              <View style={styles.statusRow}>
                <ActivityIndicator color="#ffffff" />
                <Text style={styles.mutedText}>Waiting for authorization...</Text>
              </View>
            </View>
          ) : null}

          {state.status === 'authenticated' ? (
            <View style={styles.quickConnectPanel}>
              <Text style={styles.successText}>Connected as {session?.user.Name ?? 'Jellyfin user'}</Text>
              <Text style={styles.mutedText}>Your Quick Connect session is stored in memory for this run.</Text>
              <MeercastPlayback />
            </View>
          ) : null}

          {state.message ? (
            <Text style={state.status === 'failed' ? styles.errorText : styles.messageText}>{state.message}</Text>
          ) : null}

          <View style={styles.actions}>
            {state.status === 'editingServer' || state.status === 'failed' ? (
              <Pressable
                accessibilityRole="button"
                focusable
                hasTVPreferredFocus
                onBlur={() => {
                  setFocusedControl((currentFocus) => (currentFocus === 'connect' ? null : currentFocus));
                }}
                onFocus={() => {
                  setFocusedControl('connect');
                }}
                onPress={connectToServer}
                style={[styles.primaryButton, focusedControl === 'connect' ? styles.focusedControl : null]}
              >
                <Text style={styles.primaryButtonText}>Connect</Text>
              </Pressable>
            ) : null}

            {state.status === 'quickConnectPending' ? (
              <Pressable
                accessibilityRole="button"
                focusable
                hasTVPreferredFocus
                onBlur={() => {
                  setFocusedControl((currentFocus) => (currentFocus === 'cancel' ? null : currentFocus));
                }}
                onFocus={() => {
                  setFocusedControl('cancel');
                }}
                onPress={actions.cancelQuickConnect}
                style={[styles.secondaryButton, focusedControl === 'cancel' ? styles.focusedControl : null]}
              >
                <Text style={styles.secondaryButtonText}>Cancel</Text>
              </Pressable>
            ) : null}

            {state.status === 'serverReady' || state.status === 'authenticated' || state.status === 'failed' ? (
              <Pressable
                accessibilityRole="button"
                focusable
                onBlur={() => {
                  setFocusedControl((currentFocus) => (currentFocus === 'change-server' ? null : currentFocus));
                }}
                onFocus={() => {
                  setFocusedControl('change-server');
                }}
                onPress={actions.editServer}
                style={[styles.secondaryButton, focusedControl === 'change-server' ? styles.focusedControl : null]}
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

const styles = StyleSheet.create({
  container: {
    flex: 1,
    backgroundColor: '#000000',
  },
  scrollContent: {
    flexGrow: 1,
    alignItems: 'center',
    justifyContent: 'center',
    padding: 24,
  },
  content: {
    width: '100%',
    maxWidth: 420,
    gap: 22,
  },
  title: {
    color: '#ffffff',
    fontSize: 48,
    fontWeight: '800',
    letterSpacing: 0,
    textAlign: 'center',
  },
  section: {
    gap: 10,
  },
  label: {
    color: '#ffffff',
    fontSize: 14,
    fontWeight: '800',
  },
  input: {
    backgroundColor: '#ffffff',
    borderRadius: 8,
    borderColor: 'transparent',
    borderWidth: 2,
    color: '#111111',
    fontSize: 16,
    minHeight: 44,
    paddingHorizontal: 12,
    paddingVertical: 10,
  },
  statusRow: {
    alignItems: 'center',
    flexDirection: 'row',
    gap: 10,
  },
  mutedText: {
    color: '#a3a3a3',
    flexShrink: 1,
    fontSize: 14,
  },
  serverDetails: {
    color: '#a3a3a3',
    fontSize: 13,
  },
  userList: {
    gap: 10,
  },
  userRow: {
    alignItems: 'center',
    backgroundColor: '#171717',
    borderColor: '#171717',
    borderRadius: 8,
    borderWidth: 1,
    flexDirection: 'row',
    gap: 12,
    minHeight: 58,
    paddingHorizontal: 12,
    paddingVertical: 10,
  },
  selectedUserRow: {
    borderColor: '#0a84ff',
  },
  focusedControl: {
    borderColor: '#ffffff',
    shadowColor: '#ffffff',
    shadowOffset: { height: 0, width: 0 },
    shadowOpacity: 0.45,
    shadowRadius: 10,
    transform: [{ scale: 1.03 }],
  },
  avatar: {
    alignItems: 'center',
    justifyContent: 'center',
    width: 28,
  },
  avatarText: {
    color: '#ffffff',
    fontSize: 18,
    fontWeight: '700',
  },
  userText: {
    flex: 1,
    gap: 2,
  },
  userName: {
    color: '#ffffff',
    fontSize: 15,
    fontWeight: '700',
  },
  userMeta: {
    color: '#a3a3a3',
    fontSize: 12,
    fontWeight: '600',
  },
  quickConnectPanel: {
    backgroundColor: '#171717',
    borderRadius: 8,
    gap: 12,
    padding: 16,
  },
  playbackPanel: {
    gap: 12,
  },
  videoPlayer: {
    aspectRatio: 16 / 9,
    backgroundColor: '#000000',
    width: '100%',
  },
  videoTitle: {
    color: '#ffffff',
    fontSize: 16,
    fontWeight: '800',
  },
  quickConnectCode: {
    color: '#ffffff',
    fontSize: 38,
    fontWeight: '800',
    letterSpacing: 2,
    textAlign: 'center',
  },
  successText: {
    color: '#34d399',
    fontSize: 18,
    fontWeight: '800',
  },
  messageText: {
    color: '#fbbf24',
    fontSize: 14,
  },
  errorText: {
    color: '#f87171',
    fontSize: 14,
  },
  actions: {
    alignItems: 'center',
    flexDirection: 'row',
    flexWrap: 'wrap',
    gap: 12,
    justifyContent: 'center',
  },
  primaryButton: {
    backgroundColor: '#0a84ff',
    borderColor: 'transparent',
    borderWidth: 2,
    borderRadius: 8,
    paddingHorizontal: 16,
    paddingVertical: 10,
  },
  disabledButton: {
    opacity: 0.45,
  },
  primaryButtonText: {
    color: '#ffffff',
    fontSize: 14,
    fontWeight: '800',
  },
  secondaryButton: {
    backgroundColor: '#2a2a2a',
    borderColor: 'transparent',
    borderWidth: 2,
    borderRadius: 8,
    paddingHorizontal: 14,
    paddingVertical: 10,
  },
  secondaryButtonText: {
    color: '#ffffff',
    fontSize: 14,
    fontWeight: '700',
  },
});
