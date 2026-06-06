import { type Href, useRouter } from "expo-router";
import { VideoView } from "expo-video";
import { useEffect, useRef, useState } from "react";
import { Image, Pressable, Text, View } from "react-native";

import { useMedia } from "../context/media";
import { useSession } from "../context/session";
import { styles } from "../styles";
import {
  getRankedNextPlaybackSource,
  type JellyfinApi,
  type PlaybackSource,
} from "../jellyfin/client";
import { useVideoPlayer } from "../hooks/useVideoPlayer";

const AUTH_ROUTE = "/" as Href;
const PREVIEW_ROUTE = "/preview" as Href;

type NextMediaState =
  | { media: PlaybackSource; status: "ready"; sourceItemId: string }
  | { status: "empty"; sourceItemId: string };

export default function PlayScreen() {
  const router = useRouter();
  const { current, setCurrent } = useMedia();
  const { session, status: sessionStatus, updateQueue } = useSession();

  useEffect(() => {
    if (sessionStatus === "loading") {
      return;
    }

    if (!session) {
      router.replace(AUTH_ROUTE);
      return;
    }

    if (!current) {
      router.replace(PREVIEW_ROUTE);
    }
  }, [current, router, session, sessionStatus]);

  if (sessionStatus === "loading" || !session || !current) {
    return <View style={styles.container} />;
  }

  return (
    <PlaybackPlayer
      api={session.api}
      key={current.itemId}
      media={current}
      onNaturalEnd={(completedMedia) => {
        void updateQueue({
          lastCompletedItemId: completedMedia.itemId,
          lastCompletedSeriesId: completedMedia.seriesId,
          updatedAt: new Date().toISOString(),
        });
      }}
      onPlayNext={setCurrent}
      userId={session.user.Id}
    />
  );
}

function PlaybackPlayer({
  api,
  media,
  onNaturalEnd,
  onPlayNext,
  userId,
}: {
  api: JellyfinApi;
  media: PlaybackSource;
  onNaturalEnd: (media: PlaybackSource) => void;
  onPlayNext: (media: PlaybackSource) => void;
  userId: string;
}) {
  const [focusedControl, setFocusedControl] = useState<string | null>(null);
  const [nextMediaState, setNextMediaState] = useState<NextMediaState>({
    sourceItemId: media.itemId,
    status: "empty",
  });
  const nextMedia =
    nextMediaState.sourceItemId === media.itemId &&
    nextMediaState.status === "ready"
      ? nextMediaState.media
      : null;
  const nextMediaRef = useRef<PlaybackSource | null>(nextMedia);

  useEffect(() => {
    nextMediaRef.current = nextMedia;
  }, [nextMedia]);

  const { isNearEnd, player } = useVideoPlayer({
    api,
    media,
    onNaturalEnd: () => {
      onNaturalEnd(media);

      if (nextMediaRef.current) {
        onPlayNext(nextMediaRef.current);
      }
    },
  });

  useEffect(() => {
    let isCurrent = true;

    async function loadNextMedia() {
      try {
        const source = await getRankedNextPlaybackSource(api, userId, media);

        if (!source) {
          if (isCurrent) {
            setNextMediaState({
              sourceItemId: media.itemId,
              status: "empty",
            });
          }
          return;
        }

        if (isCurrent) {
          setNextMediaState({
            media: source,
            sourceItemId: media.itemId,
            status: "ready",
          });
        }
      } catch {
        if (isCurrent) {
          setNextMediaState({
            sourceItemId: media.itemId,
            status: "empty",
          });
        }
      }
    }

    void loadNextMedia();

    return () => {
      isCurrent = false;
    };
  }, [api, media, userId]);

  return (
    <View style={styles.container}>
      <VideoView
        accessibilityLabel={`Playing ${media.title}`}
        contentFit="contain"
        nativeControls
        player={player}
        style={styles.fullscreenVideoPlayer}
      />
      {nextMedia && isNearEnd ? (
        <Pressable
          accessibilityLabel={`Play next: ${nextMedia.title}`}
          accessibilityRole="button"
          focusable
          hasTVPreferredFocus
          onBlur={() => {
            setFocusedControl((currentFocus) =>
              currentFocus === "up-next" ? null : currentFocus,
            );
          }}
          onFocus={() => {
            setFocusedControl("up-next");
          }}
          onPress={() => {
            onPlayNext(nextMedia);
          }}
          style={[
            styles.upNextTile,
            focusedControl === "up-next" ? styles.focusedControl : null,
          ]}
        >
          {nextMedia.thumbnailUri ? (
            <Image
              accessibilityLabel={`${nextMedia.title} thumbnail`}
              source={{ uri: nextMedia.thumbnailUri }}
              style={styles.upNextThumbnail}
            />
          ) : null}
          <View style={styles.upNextDetails}>
            <Text style={styles.upNextLabel}>Up Next</Text>
            <Text style={styles.upNextTitle}>{nextMedia.title}</Text>
          </View>
          <Text accessibilityLabel="Play next" style={styles.upNextPlayIcon}>
            ▶
          </Text>
        </Pressable>
      ) : null}
    </View>
  );
}
