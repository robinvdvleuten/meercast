import { type Href, useRouter } from "expo-router";
import { VideoView } from "expo-video";
import { useEffect, useState } from "react";
import { Image, Pressable, Text, View } from "react-native";

import { useMedia } from "./context/media";
import { useSession } from "./context/session";
import { styles } from "./styles";
import {
  findNextTaggedVideo,
  getPlaybackSource,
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
  const { session, status: sessionStatus } = useSession();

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
      onPlayNext={setCurrent}
      userId={session.user.Id}
    />
  );
}

function PlaybackPlayer({
  api,
  media,
  onPlayNext,
  userId,
}: {
  api: JellyfinApi;
  media: PlaybackSource;
  onPlayNext: (media: PlaybackSource) => void;
  userId: string;
}) {
  const [focusedControl, setFocusedControl] = useState<string | null>(null);
  const [nextMediaState, setNextMediaState] = useState<NextMediaState>({
    sourceItemId: media.itemId,
    status: "empty",
  });
  const { isNearEnd, player } = useVideoPlayer({ api, media });
  const nextMedia =
    nextMediaState.sourceItemId === media.itemId &&
    nextMediaState.status === "ready"
      ? nextMediaState.media
      : null;

  useEffect(() => {
    let isCurrent = true;

    async function loadNextMedia() {
      try {
        const nextItem = await findNextTaggedVideo(api, userId, media.itemId);

        if (!nextItem) {
          if (isCurrent) {
            setNextMediaState({
              sourceItemId: media.itemId,
              status: "empty",
            });
          }
          return;
        }

        const source = await getPlaybackSource(api, nextItem, userId);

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
  }, [api, media.itemId, userId]);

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
