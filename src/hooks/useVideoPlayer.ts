import { useEventListener } from "expo";
import {
  useVideoPlayer as useExpoVideoPlayer,
  type VideoPlayer,
  type VideoPlayerStatus,
  type VideoSource,
} from "expo-video";
import { useCallback, useEffect, useRef, useState } from "react";

import type { JellyfinClient, PlaybackSource } from "../jellyfin/client";
import { errorMessage, log } from "../logger";

const PLAYBACK_REPORTING_INTERVAL_SECONDS = 10;
const UP_NEXT_REMAINING_SECONDS = 30;

type VideoPlayerOptions = {
  source: PlaybackSource | null;
};

type PlaystateReportingOptions = {
  client: JellyfinClient;
  onNaturalEnd?: () => void;
  onPlaybackProgress?: (positionSeconds: number) => void;
  player: VideoPlayer;
  source: PlaybackSource | null;
};

type PersistentVideoPlayerState = {
  isNearEnd: boolean;
  isPlaying: boolean;
  player: VideoPlayer;
  status: PersistentVideoStatus;
};

export type PersistentVideoStatus =
  | { status: "idle" }
  | { status: "loading" }
  | { message: string; status: "error" }
  | { status: "ready" };

function toVideoSource(source: PlaybackSource): VideoSource {
  return {
    contentType: source.contentType,
    headers: source.headers,
    metadata: {
      title: source.title,
    },
    uri: source.uri,
  };
}

function seekToResumePosition(player: VideoPlayer, source: PlaybackSource) {
  player.currentTime = source.resumePositionSeconds;
}

function setBackgroundPlaybackActive(player: VideoPlayer, isActive: boolean) {
  player.staysActiveInBackground = isActive;
}

function toPersistentVideoStatus(
  status: VideoPlayerStatus,
): PersistentVideoStatus {
  switch (status) {
    case "error":
      return {
        message: "Unable to play this video.",
        status: "error",
      };
    case "loading":
      return { status: "loading" };
    case "readyToPlay":
      return { status: "ready" };
    case "idle":
      return { status: "idle" };
  }
}

function logReportingFailure(event: string, promise: Promise<void>) {
  void promise.catch((error) => {
    log.error(event, {
      error: errorMessage(error),
    });
  });
}

function useLatestValue<TValue>(value: TValue) {
  const ref = useRef(value);

  useEffect(() => {
    ref.current = value;
  });

  return ref;
}

export function usePersistentVideoPlayer({
  source,
}: VideoPlayerOptions): PersistentVideoPlayerState {
  const [isPlaying, setIsPlaying] = useState(false);
  const [isNearEnd, setIsNearEnd] = useState(false);
  const [status, setStatus] = useState<PersistentVideoStatus>({
    status: "idle",
  });
  const player = useExpoVideoPlayer(null, (nextPlayer) => {
    nextPlayer.allowsExternalPlayback = true;
    nextPlayer.staysActiveInBackground = nextPlayer.isExternalPlaybackActive;
    nextPlayer.timeUpdateEventInterval = PLAYBACK_REPORTING_INTERVAL_SECONDS;
  });

  useEffect(
    () => () => {
      setBackgroundPlaybackActive(player, false);
    },
    [player],
  );

  useEventListener(
    player,
    "isExternalPlaybackActiveChange",
    ({ isExternalPlaybackActive }) => {
      setBackgroundPlaybackActive(player, isExternalPlaybackActive);
    },
  );

  useEffect(() => {
    let isCurrent = true;

    async function replaceSource() {
      setIsPlaying(false);
      setIsNearEnd(false);

      if (!source) {
        setStatus({ status: "idle" });
        await player.replaceAsync(null);
        return;
      }

      setStatus({ status: "loading" });
      log.info("video.source_replace_started", {
        itemId: source.itemId,
        playSessionId: source.playSessionId,
      });

      try {
        await player.replaceAsync(toVideoSource(source));

        if (!isCurrent) {
          return;
        }

        seekToResumePosition(player, source);
        player.play();
        setStatus({ status: "ready" });
        log.info("video.source_replace_succeeded", {
          itemId: source.itemId,
          playSessionId: source.playSessionId,
          resumePositionSeconds: source.resumePositionSeconds,
        });
      } catch (error) {
        if (!isCurrent) {
          return;
        }

        log.error("video.source_replace_failed", {
          error: errorMessage(error),
          itemId: source.itemId,
          playSessionId: source.playSessionId,
        });
        setIsPlaying(false);
        setStatus({
          message: errorMessage(error, "Unable to play this video."),
          status: "error",
        });
      }
    }

    void replaceSource();

    return () => {
      isCurrent = false;
    };
  }, [player, source]);

  useEventListener(player, "statusChange", ({ error, status: nextStatus }) => {
    setStatus(
      nextStatus === "error" && error
        ? {
            message: error.message,
            status: "error",
          }
        : toPersistentVideoStatus(nextStatus),
    );
  });

  useEventListener(player, "timeUpdate", ({ currentTime }) => {
    // Only the boolean threshold is stored, so ticks far from the end do
    // not re-render the player screen every update interval.
    const remainingSeconds =
      Number.isFinite(player.duration) && player.duration > 0
        ? Math.max(0, player.duration - currentTime)
        : null;

    setIsNearEnd(
      remainingSeconds !== null &&
        remainingSeconds > 0 &&
        remainingSeconds <= UP_NEXT_REMAINING_SECONDS,
    );
  });

  useEventListener(player, "playingChange", ({ isPlaying: nextIsPlaying }) => {
    setIsPlaying(nextIsPlaying);
  });

  useEventListener(player, "playToEnd", () => {
    setIsPlaying(false);
  });

  return {
    isNearEnd,
    isPlaying,
    player,
    status,
  };
}

export function usePlaystateReporting({
  client,
  source,
  onNaturalEnd,
  onPlaybackProgress,
  player,
}: PlaystateReportingOptions) {
  const lastPositionSecondsRef = useRef(0);
  const onNaturalEndRef = useLatestValue(onNaturalEnd);
  const onPlaybackProgressRef = useLatestValue(onPlaybackProgress);
  const stopCurrentSessionRef = useRef<
    ((failed?: boolean, endedNaturally?: boolean) => void) | null
  >(null);

  const persistProgress = useCallback(() => {
    onPlaybackProgressRef.current?.(lastPositionSecondsRef.current);
  }, [onPlaybackProgressRef]);

  const reportProgress = useCallback(
    (nextSource: PlaybackSource, isPaused: boolean) => {
      logReportingFailure(
        isPaused
          ? "video.reporting_pause_failed"
          : "video.reporting_progress_failed",
        client.reportPlaybackProgress(
          nextSource,
          lastPositionSecondsRef.current,
          isPaused,
        ),
      );
      log.info(
        isPaused
          ? "video.reporting_pause_sent"
          : "video.reporting_progress_sent",
        {
          itemId: nextSource.itemId,
          isPaused,
          positionSeconds: lastPositionSecondsRef.current,
        },
      );
    },
    [client],
  );

  useEffect(() => {
    if (!source) {
      stopCurrentSessionRef.current = null;
      return;
    }

    const activeSource = source;
    let hasStopped = false;
    let hasEndedNaturally = false;
    lastPositionSecondsRef.current = activeSource.resumePositionSeconds;

    logReportingFailure(
      "video.reporting_start_failed",
      client.reportPlaybackStarted(
        activeSource,
        lastPositionSecondsRef.current,
      ),
    );
    log.info("video.reporting_start_sent", {
      itemId: activeSource.itemId,
      playSessionId: activeSource.playSessionId,
      positionSeconds: lastPositionSecondsRef.current,
    });

    function reportStopped(failed = false, endedNaturally = false) {
      if (hasStopped) {
        return;
      }

      hasStopped = true;
      hasEndedNaturally = endedNaturally;
      logReportingFailure(
        "video.reporting_stop_failed",
        client.reportPlaybackStopped(
          activeSource,
          lastPositionSecondsRef.current,
          failed,
        ),
      );
      log.info("video.reporting_stop_sent", {
        failed,
        itemId: activeSource.itemId,
        playSessionId: activeSource.playSessionId,
        positionSeconds: lastPositionSecondsRef.current,
      });
    }

    stopCurrentSessionRef.current = reportStopped;

    return () => {
      if (stopCurrentSessionRef.current === reportStopped) {
        stopCurrentSessionRef.current = null;
      }

      if (!hasEndedNaturally) {
        persistProgress();
      }

      reportStopped(false);
    };
  }, [client, persistProgress, source]);

  useEventListener(player, "playingChange", ({ isPlaying }) => {
    if (!source) {
      return;
    }

    if (isPlaying) {
      log.info("video.playing");
      reportProgress(source, false);
      return;
    }

    log.info("video.paused");
    reportProgress(source, true);
    persistProgress();
  });

  useEventListener(player, "timeUpdate", ({ currentTime }) => {
    lastPositionSecondsRef.current = currentTime;

    if (source) {
      reportProgress(source, false);
    }
  });

  useEventListener(player, "playToEnd", () => {
    if (!source) {
      return;
    }

    log.info("video.play_to_end", {
      itemId: source.itemId,
      playSessionId: source.playSessionId,
      positionSeconds: lastPositionSecondsRef.current,
    });
    stopCurrentSessionRef.current?.(false, true);
    onNaturalEndRef.current?.();
  });
}
