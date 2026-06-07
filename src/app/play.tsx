import { type Href, useRouter } from "expo-router";
import { VideoAirPlayButton, VideoView } from "expo-video";
import { useCallback, useEffect, useRef, useState } from "react";
import { ActivityIndicator, Image, Pressable, Text, View } from "react-native";

import { useMedia } from "../context/media";
import { useSession } from "../context/session";
import { styles } from "../styles";
import {
  getPlaybackSource,
  getRankedNextMedia,
  type CurrentMedia,
  type JellyfinApi,
  type PlaybackSource,
} from "../jellyfin/client";
import { useVideoPlayer } from "../hooks/useVideoPlayer";
import { errorMessage, log } from "../logger";

const AUTH_ROUTE = "/" as Href;
const PREVIEW_ROUTE = "/preview" as Href;

type NextMediaState =
  | { media: CurrentMedia; status: "ready"; sourceItemId: string }
  | { status: "empty"; sourceItemId: string };

type PlaybackState =
  | { status: "loading" }
  | { message: string; status: "failed" }
  | { source: PlaybackSource; status: "ready" };

export default function PlayScreen() {
  const router = useRouter();
  const { current, setCurrent } = useMedia();
  const { queue, session, status: sessionStatus, updateQueue } = useSession();

  useEffect(() => {
    if (sessionStatus === "loading") {
      return;
    }

    if (!session) {
      log.warn("play.redirect_missing_session");
      router.replace(AUTH_ROUTE);
      return;
    }

    if (!current) {
      log.warn("play.redirect_missing_media");
      router.replace(PREVIEW_ROUTE);
    }
  }, [current, router, session, sessionStatus]);

  const updateLastActive = useCallback(
    (media: CurrentMedia, positionSeconds: number) => {
      if (positionSeconds <= 0) {
        return;
      }

      void updateQueue({
        ...queue,
        lastActiveItemId: media.itemId,
        lastActiveSeriesId: media.seriesId,
        lastActiveUpdatedAt: new Date().toISOString(),
      });
    },
    [queue, updateQueue],
  );

  if (sessionStatus === "loading" || !session || !current) {
    return <View style={styles.container} />;
  }

  return (
    <PlaybackPlayer
      api={session.api}
      key={current.itemId}
      media={current}
      onNaturalEnd={(completedMedia) => {
        log.info("play.natural_end_queue_update", {
          itemId: completedMedia.itemId,
          seriesId: completedMedia.seriesId,
        });
        void updateQueue({
          ...queue,
          lastActiveItemId: null,
          lastActiveSeriesId: null,
          lastActiveUpdatedAt: null,
          lastCompletedItemId: completedMedia.itemId,
          lastCompletedSeriesId: completedMedia.seriesId,
          updatedAt: new Date().toISOString(),
        });
      }}
      onPlaybackProgress={updateLastActive}
      onPlayNext={setCurrent}
      userId={session.user.Id}
    />
  );
}

function PlaybackPlayer({
  api,
  media,
  onNaturalEnd,
  onPlaybackProgress,
  onPlayNext,
  userId,
}: {
  api: JellyfinApi;
  media: CurrentMedia;
  onNaturalEnd: (media: CurrentMedia) => void;
  onPlaybackProgress: (media: CurrentMedia, positionSeconds: number) => void;
  onPlayNext: (media: CurrentMedia) => void;
  userId: string;
}) {
  const [playbackState, setPlaybackState] = useState<PlaybackState>({
    status: "loading",
  });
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
  const nextMediaRef = useRef<CurrentMedia | null>(nextMedia);

  useEffect(() => {
    nextMediaRef.current = nextMedia;
  }, [nextMedia]);

  useEffect(() => {
    let isCurrent = true;

    async function loadPlaybackSource() {
      setPlaybackState({ status: "loading" });
      log.info("play.playback_source_lookup_started", {
        itemId: media.itemId,
        userId,
      });

      try {
        const source = await getPlaybackSource(api, media, userId);

        if (isCurrent) {
          setPlaybackState({ source, status: "ready" });
          log.info("play.playback_source_lookup_succeeded", {
            itemId: media.itemId,
            mediaSourceId: source.mediaSourceId,
            playSessionId: source.playSessionId,
          });
        }
      } catch (error) {
        if (isCurrent) {
          log.error("play.playback_source_lookup_failed", {
            error: errorMessage(error),
            itemId: media.itemId,
          });
          setPlaybackState({
            message:
              error instanceof Error
                ? error.message
                : "Unable to start playback.",
            status: "failed",
          });
        }
      }
    }

    void loadPlaybackSource();

    return () => {
      isCurrent = false;
    };
  }, [api, media, userId]);

  useEffect(() => {
    let isCurrent = true;

    async function loadNextMedia() {
      try {
        const source = await getRankedNextMedia(api, userId, media);

        if (!source) {
          if (isCurrent) {
            setNextMediaState({
              sourceItemId: media.itemId,
              status: "empty",
            });
            log.info("play.next_media_empty", {
              itemId: media.itemId,
              seriesId: media.seriesId,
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
          log.info("play.next_media_ready", {
            itemId: source.itemId,
            seriesId: source.seriesId,
            sourceItemId: media.itemId,
          });
        }
      } catch (error) {
        if (isCurrent) {
          setNextMediaState({
            sourceItemId: media.itemId,
            status: "empty",
          });
          log.error("play.next_media_lookup_failed", {
            error: errorMessage(error),
            itemId: media.itemId,
          });
        }
      }
    }

    void loadNextMedia();

    return () => {
      isCurrent = false;
    };
  }, [api, media, userId]);

  if (playbackState.status === "loading") {
    return (
      <View style={styles.container}>
        <View style={styles.statusRow}>
          <ActivityIndicator color="#ffffff" />
          <Text style={styles.mutedText}>Starting playback...</Text>
        </View>
      </View>
    );
  }

  if (playbackState.status === "failed") {
    return (
      <View style={styles.container}>
        <Text style={styles.errorText}>{playbackState.message}</Text>
      </View>
    );
  }

  return (
    <ResolvedPlaybackPlayer
      api={api}
      focusedControl={focusedControl}
      media={media}
      nextMedia={nextMedia}
      onFocusControl={setFocusedControl}
      onNaturalEnd={onNaturalEnd}
      onPlaybackProgress={onPlaybackProgress}
      onPlayNext={onPlayNext}
      playbackSource={playbackState.source}
    />
  );
}

function ResolvedPlaybackPlayer({
  api,
  focusedControl,
  media,
  nextMedia,
  onFocusControl,
  onNaturalEnd,
  onPlaybackProgress,
  onPlayNext,
  playbackSource,
}: {
  api: JellyfinApi;
  focusedControl: string | null;
  media: CurrentMedia;
  nextMedia: CurrentMedia | null;
  onFocusControl: (control: string | null) => void;
  onNaturalEnd: (media: CurrentMedia) => void;
  onPlaybackProgress: (media: CurrentMedia, positionSeconds: number) => void;
  onPlayNext: (media: CurrentMedia) => void;
  playbackSource: PlaybackSource;
}) {
  const nextMediaRef = useRef<CurrentMedia | null>(nextMedia);

  useEffect(() => {
    nextMediaRef.current = nextMedia;
  }, [nextMedia]);

  const { isNearEnd, player } = useVideoPlayer({
    api,
    media: playbackSource,
    onNaturalEnd: () => {
      onNaturalEnd(media);

      if (nextMediaRef.current) {
        log.info("play.natural_end_autoplay_next", {
          itemId: nextMediaRef.current.itemId,
          seriesId: nextMediaRef.current.seriesId,
          sourceItemId: media.itemId,
        });
        onPlayNext(nextMediaRef.current);
      }
    },
    onPlaybackProgress: (positionSeconds) => {
      onPlaybackProgress(media, positionSeconds);
    },
  });

  return (
    <View style={styles.container}>
      <VideoView
        accessibilityLabel={`Playing ${media.title}`}
        contentFit="contain"
        fullscreenOptions={{ enable: true, orientation: "landscape" }}
        nativeControls
        player={player}
        style={styles.fullscreenVideoPlayer}
      />
      <View style={styles.airPlayButtonContainer}>
        <VideoAirPlayButton
          accessibilityLabel="AirPlay"
          activeTint="#0a84ff"
          prioritizeVideoDevices
          style={styles.airPlayButton}
          tint="#ffffff"
        />
      </View>
      {nextMedia && isNearEnd ? (
        <Pressable
          accessibilityLabel={`Play next: ${nextMedia.title}`}
          accessibilityRole="button"
          focusable
          hasTVPreferredFocus
          onBlur={() => {
            onFocusControl(
              focusedControl === "up-next" ? null : focusedControl,
            );
          }}
          onFocus={() => {
            onFocusControl("up-next");
          }}
          onPress={() => {
            log.info("play.up_next_pressed", {
              itemId: nextMedia.itemId,
              seriesId: nextMedia.seriesId,
              sourceItemId: media.itemId,
            });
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
