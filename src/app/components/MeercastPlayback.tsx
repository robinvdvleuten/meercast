import { useVideoPlayer, VideoView } from 'expo-video';
import { useEffect, useState } from 'react';
import { ActivityIndicator, Pressable, Text, View } from 'react-native';

import { useSession } from '../context/session';
import { styles } from '../styles';
import { findFirstTaggedVideo, getPlaybackSource, type PlaybackSource } from '../../jellyfin/client';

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

export function MeercastPlayback() {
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
