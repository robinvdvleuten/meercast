import { useEventListener } from "expo";
import {
  useVideoPlayer as useExpoVideoPlayer,
  type VideoPlayer,
} from "expo-video";
import { useCallback, useEffect, useRef, useState } from "react";

import type { JellyfinApi, PlaybackSource } from "../jellyfin/client";
import {
  reportPlaybackProgress,
  reportPlaybackStarted,
  reportPlaybackStopped,
} from "../jellyfin/client";
import { errorMessage, log } from "../logger";

const PLAYBACK_REPORTING_INTERVAL_SECONDS = 10;
const UP_NEXT_REMAINING_SECONDS = 30;

type VideoPlayerOptions = {
  api: JellyfinApi;
  media: PlaybackSource;
  onNaturalEnd?: () => void;
  onPlaybackProgress?: (positionSeconds: number) => void;
};

type VideoPlayerState = {
  isNearEnd: boolean;
  player: VideoPlayer;
  remainingSeconds: number | null;
};

function ignoreReportingFailure(event: string, promise: Promise<void>) {
  void promise.catch((error) => {
    log.error(event, {
      error: errorMessage(error),
    });
  });
}

export function useVideoPlayer({
  api,
  media,
  onNaturalEnd,
  onPlaybackProgress,
}: VideoPlayerOptions): VideoPlayerState {
  const lastPositionSecondsRef = useRef(0);
  const hasReportedStartRef = useRef(false);
  const hasReportedStoppedRef = useRef(false);
  const hasHandledNaturalEndRef = useRef(false);
  const [remainingSeconds, setRemainingSeconds] = useState<number | null>(null);

  const player = useExpoVideoPlayer(
    {
      contentType: "hls",
      metadata: {
        title: media.title,
      },
      uri: media.uri,
    },
    (nextPlayer) => {
      nextPlayer.allowsExternalPlayback = true;
      nextPlayer.timeUpdateEventInterval = PLAYBACK_REPORTING_INTERVAL_SECONDS;
      nextPlayer.play();
    },
  );

  const reportStartOnce = useCallback(() => {
    if (hasReportedStartRef.current) {
      return;
    }

    hasReportedStartRef.current = true;
    ignoreReportingFailure(
      "video.reporting_start_failed",
      reportPlaybackStarted(api, media, lastPositionSecondsRef.current),
    );
    log.info("video.reporting_start_sent", {
      itemId: media.itemId,
      positionSeconds: lastPositionSecondsRef.current,
    });
  }, [api, media]);

  const reportProgress = useCallback(
    (isPaused: boolean) => {
      if (!hasReportedStartRef.current) {
        return;
      }

      ignoreReportingFailure(
        isPaused
          ? "video.reporting_pause_failed"
          : "video.reporting_progress_failed",
        reportPlaybackProgress(
          api,
          media,
          lastPositionSecondsRef.current,
          isPaused,
        ),
      );
      log.info(
        isPaused
          ? "video.reporting_pause_sent"
          : "video.reporting_progress_sent",
        {
          itemId: media.itemId,
          isPaused,
          positionSeconds: lastPositionSecondsRef.current,
        },
      );
    },
    [api, media],
  );

  const reportStoppedOnce = useCallback(
    (failed = false) => {
      if (hasReportedStoppedRef.current) {
        return;
      }

      hasReportedStoppedRef.current = true;
      ignoreReportingFailure(
        "video.reporting_stop_failed",
        reportPlaybackStopped(
          api,
          media,
          lastPositionSecondsRef.current,
          failed,
        ),
      );
      log.info("video.reporting_stop_sent", {
        failed,
        itemId: media.itemId,
        positionSeconds: lastPositionSecondsRef.current,
      });
    },
    [api, media],
  );

  useEventListener(player, "playingChange", ({ isPlaying }) => {
    if (isPlaying) {
      log.info("video.playing");
      reportStartOnce();
      reportProgress(false);
      return;
    }

    log.info("video.paused");
    reportProgress(true);
  });

  useEventListener(player, "timeUpdate", ({ currentTime }) => {
    lastPositionSecondsRef.current = currentTime;

    if (hasReportedStartRef.current) {
      onPlaybackProgress?.(currentTime);
    }

    if (Number.isFinite(player.duration) && player.duration > 0) {
      setRemainingSeconds(Math.max(0, player.duration - currentTime));
    } else {
      setRemainingSeconds(null);
    }

    reportProgress(false);
  });

  useEventListener(player, "playToEnd", () => {
    log.info("video.play_to_end", {
      itemId: media.itemId,
      positionSeconds: lastPositionSecondsRef.current,
    });
    reportStoppedOnce(false);

    if (hasHandledNaturalEndRef.current) {
      return;
    }

    hasHandledNaturalEndRef.current = true;
    onNaturalEnd?.();
  });

  useEffect(
    () => () => {
      reportStoppedOnce(false);
    },
    [reportStoppedOnce],
  );

  return {
    isNearEnd:
      remainingSeconds !== null &&
      remainingSeconds > 0 &&
      remainingSeconds <= UP_NEXT_REMAINING_SECONDS,
    player,
    remainingSeconds,
  };
}
