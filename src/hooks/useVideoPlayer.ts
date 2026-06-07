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

const PLAYBACK_REPORTING_INTERVAL_SECONDS = 10;
const UP_NEXT_REMAINING_SECONDS = 30;

type VideoPlayerOptions = {
  api: JellyfinApi;
  media: PlaybackSource;
  onNaturalEnd?: () => void;
};

type VideoPlayerState = {
  isNearEnd: boolean;
  player: VideoPlayer;
  remainingSeconds: number | null;
};

function ignoreReportingFailure(promise: Promise<void>) {
  void promise.catch(() => undefined);
}

export function useVideoPlayer({
  api,
  media,
  onNaturalEnd,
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
      reportPlaybackStarted(api, media, lastPositionSecondsRef.current),
    );
  }, [api, media]);

  const reportProgress = useCallback(
    (isPaused: boolean) => {
      if (!hasReportedStartRef.current) {
        return;
      }

      ignoreReportingFailure(
        reportPlaybackProgress(
          api,
          media,
          lastPositionSecondsRef.current,
          isPaused,
        ),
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
        reportPlaybackStopped(
          api,
          media,
          lastPositionSecondsRef.current,
          failed,
        ),
      );
    },
    [api, media],
  );

  useEventListener(player, "playingChange", ({ isPlaying }) => {
    if (isPlaying) {
      reportStartOnce();
      reportProgress(false);
      return;
    }

    reportProgress(true);
  });

  useEventListener(player, "timeUpdate", ({ currentTime }) => {
    lastPositionSecondsRef.current = currentTime;

    if (Number.isFinite(player.duration) && player.duration > 0) {
      setRemainingSeconds(Math.max(0, player.duration - currentTime));
    } else {
      setRemainingSeconds(null);
    }

    reportProgress(false);
  });

  useEventListener(player, "playToEnd", () => {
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
