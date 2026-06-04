import { StatusBar } from 'expo-status-bar';
import { useCallback, useEffect, useState } from 'react';
import { ActivityIndicator, Pressable, StyleSheet, Text, View } from 'react-native';
import { type ServerInfo, getServerInfo } from '../jellyfin/client';

type ConnectionState =
  | { status: 'loading' }
  | { status: 'connected'; serverInfo: ServerInfo }
  | { status: 'failed'; message: string };

export default function HomeScreen() {
  const [connectionState, setConnectionState] = useState<ConnectionState>({ status: 'loading' });

  const connect = useCallback(async () => {
    setConnectionState({ status: 'loading' });

    try {
      const serverInfo = await getServerInfo();
      setConnectionState({ status: 'connected', serverInfo });
    } catch (error) {
      const message = error instanceof Error ? error.message : 'Unable to reach the Jellyfin demo server.';

      setConnectionState({ status: 'failed', message });
    }
  }, []);

  useEffect(() => {
    void connect();
  }, [connect]);

  return (
    <View style={styles.container}>
      <View style={styles.content}>
        <Text style={styles.eyebrow}>Meercast</Text>
        <Text style={styles.title}>Jellyfin demo connection</Text>

        {connectionState.status === 'loading' ? (
          <View style={styles.statusRow}>
            <ActivityIndicator />
            <Text style={styles.statusText}>Connecting to the Jellyfin demo server...</Text>
          </View>
        ) : null}

        {connectionState.status === 'connected' ? (
          <View style={styles.result}>
            <Text style={styles.successLabel}>Connected</Text>
            <Text style={styles.serverName}>{connectionState.serverInfo.ServerName ?? 'Jellyfin demo server'}</Text>
            <Text style={styles.serverVersion}>Version {connectionState.serverInfo.Version ?? 'unknown'}</Text>
          </View>
        ) : null}

        {connectionState.status === 'failed' ? (
          <View style={styles.result}>
            <Text style={styles.errorLabel}>Connection failed</Text>
            <Text style={styles.errorText}>{connectionState.message}</Text>
            <Pressable accessibilityRole="button" style={styles.retryButton} onPress={connect}>
              <Text style={styles.retryButtonText}>Retry</Text>
            </Pressable>
          </View>
        ) : null}
      </View>
      <StatusBar style="auto" />
    </View>
  );
}

const styles = StyleSheet.create({
  container: {
    flex: 1,
    backgroundColor: '#f7f8fa',
    alignItems: 'center',
    justifyContent: 'center',
    padding: 24,
  },
  content: {
    width: '100%',
    maxWidth: 420,
    gap: 18,
  },
  eyebrow: {
    color: '#4b5563',
    fontSize: 14,
    fontWeight: '700',
    letterSpacing: 0,
    textTransform: 'uppercase',
  },
  title: {
    color: '#111827',
    fontSize: 30,
    fontWeight: '700',
    letterSpacing: 0,
  },
  statusRow: {
    alignItems: 'center',
    flexDirection: 'row',
    gap: 12,
  },
  statusText: {
    color: '#374151',
    flex: 1,
    fontSize: 16,
  },
  result: {
    gap: 10,
  },
  successLabel: {
    color: '#047857',
    fontSize: 16,
    fontWeight: '700',
  },
  serverName: {
    color: '#111827',
    fontSize: 22,
    fontWeight: '700',
  },
  serverVersion: {
    color: '#4b5563',
    fontSize: 16,
  },
  errorLabel: {
    color: '#b91c1c',
    fontSize: 16,
    fontWeight: '700',
  },
  errorText: {
    color: '#374151',
    fontSize: 16,
  },
  retryButton: {
    alignItems: 'center',
    alignSelf: 'flex-start',
    backgroundColor: '#111827',
    borderRadius: 8,
    marginTop: 8,
    paddingHorizontal: 18,
    paddingVertical: 12,
  },
  retryButtonText: {
    color: '#ffffff',
    fontSize: 16,
    fontWeight: '700',
  },
});
