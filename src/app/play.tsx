import { Redirect } from "expo-router";
import { useKeepAwake } from "expo-keep-awake";
import { VideoView } from "expo-video";
import { useCallback, useEffect, useRef, useState } from "react";
import { ActivityIndicator, Image, Pressable, Text, View } from "react-native";

import { useMedia } from "../context/media";
import { useSession } from "../context/session";
import { useJellyfinClient } from "../hooks/useJellyfinClient";
import { useStyles } from "../styles";
import { useTheme } from "../theme";
import {
  type CurrentMedia,
  type JellyfinClient,
  type PlaybackSource,
} from "../jellyfin/client";
import {
  pushRecentItem,
  pushRecentSeries,
} from "../playback/PlaybackCandidateRanker";
import {
  usePersistentVideoPlayer,
  usePlaystateReporting,
} from "../hooks/useVideoPlayer";
import { errorMessage, log } from "../logger";

const AUTH_ROUTE = "/";
const PREVIEW_ROUTE = "/preview";
const PLAYBACK_KEEP_AWAKE_TAG = "meercast.video.playback";

type NextMediaState =
  | { media: CurrentMedia; status: "ready"; sourceItemId: string }
  | { status: "empty"; sourceItemId: string };

type PlaybackState =
  | { itemId: string; status: "loading" }
  | { itemId: string; message: string; status: "failed" }
  | { itemId: string; source: PlaybackSource; status: "ready" };

export default function PlayScreen() {
  const styles = useStyles();
  const { current, setCurrent } = useMedia();
  const { queue, session, status: sessionStatus, updateQueue } = useSession();
  const client = useJellyfinClient();

  // The persisted payload only changes when the item changes (the timestamp
  // has no freshness consumer), so repeated pause/stop callbacks for the same
  // item skip the storage write entirely.
  const lastActiveWrittenItemIdRef = useRef<string | null>(null);
  const updateLastActive = useCallback(
    (media: CurrentMedia, positionSeconds: number) => {
      if (
        positionSeconds <= 0 ||
        lastActiveWrittenItemIdRef.current === media.itemId
      ) {
        return;
      }

      lastActiveWrittenItemIdRef.current = media.itemId;
      void updateQueue((currentQueue) => ({
        ...currentQueue,
        lastActiveItemId: media.itemId,
        lastActiveSeriesId: media.seriesId,
        lastActiveUpdatedAt: new Date().toISOString(),
      }));
    },
    [updateQueue],
  );

  if (sessionStatus === "loading") {
    return <View style={styles.container} />;
  }

  if (!session) {
    return <Redirect href={AUTH_ROUTE} />;
  }

  if (!current) {
    return <Redirect href={PREVIEW_ROUTE} />;
  }

  if (!client) {
    return <View style={styles.container} />;
  }

  return (
    <PlaybackPlayer
      client={client}
      media={current}
      recentCompletedItemIds={queue.recentCompletedItemIds}
      recentCompletedSeriesIds={queue.recentCompletedSeriesIds}
      onNaturalEnd={(completedMedia) => {
        log.info("play.natural_end_queue_update", {
          itemId: completedMedia.itemId,
          seriesId: completedMedia.seriesId,
        });
        // A rewatch after a natural end must persist lastActive again.
        lastActiveWrittenItemIdRef.current = null;
        void updateQueue((currentQueue) => ({
          ...currentQueue,
          lastActiveItemId: null,
          lastActiveSeriesId: null,
          lastActiveUpdatedAt: null,
          lastCompletedItemId: completedMedia.itemId,
          lastCompletedSeriesId: completedMedia.seriesId,
          recentCompletedItemIds: pushRecentItem(
            currentQueue.recentCompletedItemIds,
            completedMedia.itemId,
          ),
          recentCompletedSeriesIds: pushRecentSeries(
            currentQueue.recentCompletedSeriesIds,
            completedMedia.seriesId,
          ),
          updatedAt: new Date().toISOString(),
        }));
      }}
      onPlaybackProgress={updateLastActive}
      onPlayNext={setCurrent}
    />
  );
}

function PlaybackPlayer({
  client,
  media,
  onNaturalEnd,
  onPlaybackProgress,
  onPlayNext,
  recentCompletedItemIds,
  recentCompletedSeriesIds,
}: {
  client: JellyfinClient;
  media: CurrentMedia;
  onNaturalEnd: (media: CurrentMedia) => void;
  onPlaybackProgress: (media: CurrentMedia, positionSeconds: number) => void;
  onPlayNext: (media: CurrentMedia) => void;
  recentCompletedItemIds?: string[] | null;
  recentCompletedSeriesIds?: string[] | null;
}) {
  const styles = useStyles();
  const { colors } = useTheme();
  const [playbackState, setPlaybackState] = useState<PlaybackState>({
    itemId: media.itemId,
    status: "loading",
  });
  const [nextMediaState, setNextMediaState] = useState<NextMediaState>({
    sourceItemId: media.itemId,
    status: "empty",
  });
  const pendingNaturalEndItemIdRef = useRef<string | null>(null);
  // Playback source resolved ahead of time for the up-next item, so the
  // natural-end swap does not wait on a PlaybackInfo round trip.
  const prefetchedSourceRef = useRef<{
    client: JellyfinClient;
    source: PlaybackSource;
  } | null>(null);
  const nextMedia =
    nextMediaState.sourceItemId === media.itemId &&
    nextMediaState.status === "ready"
      ? nextMediaState.media
      : null;
  const playbackSource =
    playbackState.itemId === media.itemId && playbackState.status === "ready"
      ? playbackState.source
      : null;
  const {
    isNearEnd,
    isPlaying,
    player,
    status: videoStatus,
  } = usePersistentVideoPlayer({
    source: playbackSource,
  });

  const playNext = useCallback(
    (nextMediaToPlay: CurrentMedia) => {
      pendingNaturalEndItemIdRef.current = null;
      onPlayNext(nextMediaToPlay);
    },
    [onPlayNext],
  );

  usePlaystateReporting({
    client,
    onNaturalEnd: () => {
      onNaturalEnd(media);

      if (!nextMedia) {
        pendingNaturalEndItemIdRef.current = media.itemId;
        log.info("play.natural_end_waiting_for_next", {
          itemId: media.itemId,
          seriesId: media.seriesId,
        });
        return;
      }

      log.info("play.natural_end_autoplay_next", {
        itemId: nextMedia.itemId,
        seriesId: nextMedia.seriesId,
        sourceItemId: media.itemId,
      });
      playNext(nextMedia);
    },
    onPlaybackProgress: (positionSeconds) => {
      onPlaybackProgress(media, positionSeconds);
    },
    player,
    source: playbackSource,
  });

  useEffect(() => {
    let isCurrent = true;

    async function loadPlaybackSource() {
      const prefetched = prefetchedSourceRef.current;

      if (
        prefetched &&
        prefetched.client === client &&
        prefetched.source.itemId === media.itemId
      ) {
        prefetchedSourceRef.current = null;
        setPlaybackState({
          itemId: media.itemId,
          source: prefetched.source,
          status: "ready",
        });
        log.info("play.playback_source_prefetch_used", {
          itemId: media.itemId,
          playSessionId: prefetched.source.playSessionId,
        });
        return;
      }

      setPlaybackState({ itemId: media.itemId, status: "loading" });
      log.info("play.playback_source_lookup_started", {
        itemId: media.itemId,
      });

      try {
        const source = await client.getPlaybackSource(media);

        if (isCurrent) {
          setPlaybackState({
            itemId: media.itemId,
            source,
            status: "ready",
          });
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
            itemId: media.itemId,
            message: errorMessage(error, "Unable to start playback."),
            status: "failed",
          });
        }
      }
    }

    void loadPlaybackSource();

    return () => {
      isCurrent = false;
    };
  }, [client, media]);

  useEffect(() => {
    if (!isNearEnd || !nextMedia) {
      return;
    }

    let isCurrent = true;
    const upNext = nextMedia;

    async function prefetchNextPlaybackSource() {
      try {
        const source = await client.getPlaybackSource(upNext);

        if (isCurrent) {
          prefetchedSourceRef.current = { client, source };
          log.info("play.next_source_prefetched", {
            itemId: upNext.itemId,
            playSessionId: source.playSessionId,
          });
        }
      } catch (error) {
        // Best-effort: the regular lookup runs when the item starts.
        log.info("play.next_source_prefetch_failed", {
          error: errorMessage(error),
          itemId: upNext.itemId,
        });
      }
    }

    void prefetchNextPlaybackSource();

    return () => {
      isCurrent = false;
    };
  }, [client, isNearEnd, nextMedia]);

  useEffect(() => {
    let isCurrent = true;

    async function loadNextMedia() {
      try {
        const source = await client.getRankedNextMedia(media, {
          recentItemIds: recentCompletedItemIds,
          recentSeriesIds: recentCompletedSeriesIds,
        });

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
            if (pendingNaturalEndItemIdRef.current === media.itemId) {
              pendingNaturalEndItemIdRef.current = null;
            }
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
          if (pendingNaturalEndItemIdRef.current === media.itemId) {
            log.info("play.natural_end_autoplay_next", {
              itemId: source.itemId,
              seriesId: source.seriesId,
              sourceItemId: media.itemId,
            });
            playNext(source);
          }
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
          if (pendingNaturalEndItemIdRef.current === media.itemId) {
            pendingNaturalEndItemIdRef.current = null;
          }
        }
      }
    }

    void loadNextMedia();

    return () => {
      isCurrent = false;
    };
  }, [
    client,
    media,
    playNext,
    recentCompletedItemIds,
    recentCompletedSeriesIds,
  ]);

  const isLoadingPlaybackSource =
    playbackState.itemId !== media.itemId || playbackState.status === "loading";
  const isLoadingVideo =
    playbackSource !== null && videoStatus.status === "loading";

  if (isLoadingPlaybackSource || isLoadingVideo) {
    return (
      <View style={styles.container}>
        <View style={styles.statusRow}>
          <ActivityIndicator color={colors.accent} />
          <Text style={styles.mutedText}>Starting playback...</Text>
        </View>
      </View>
    );
  }

  if (
    playbackState.status === "failed" &&
    playbackState.itemId === media.itemId
  ) {
    return (
      <View style={styles.container}>
        <Text style={styles.errorText}>{playbackState.message}</Text>
      </View>
    );
  }

  if (videoStatus.status === "error") {
    return (
      <View style={styles.container}>
        <Text style={styles.errorText}>{videoStatus.message}</Text>
      </View>
    );
  }

  return (
    <View style={styles.container}>
      {isPlaying ? <PlaybackKeepAwake /> : null}
      <VideoView
        accessibilityLabel={`Playing ${media.title}`}
        contentFit="contain"
        fullscreenOptions={{ enable: true, orientation: "landscape" }}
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
          onPress={() => {
            log.info("play.up_next_pressed", {
              itemId: nextMedia.itemId,
              seriesId: nextMedia.seriesId,
              sourceItemId: media.itemId,
            });
            playNext(nextMedia);
          }}
          style={({ focused, pressed }) => [
            styles.upNextTile,
            focused ? styles.focusedControl : null,
            pressed ? styles.pressed : null,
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

function PlaybackKeepAwake() {
  useKeepAwake(PLAYBACK_KEEP_AWAKE_TAG);

  return null;
}
