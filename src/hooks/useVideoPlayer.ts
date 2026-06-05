import { useEventListener } from "expo";
import {
  useVideoPlayer as useExpoVideoPlayer,
  type VideoPlayer,
} from "expo-video";
import { useCallback, useEffect, useRef } from "react";

import type { JellyfinApi, PlaybackSource } from "../jellyfin/client";
import {
  reportPlaybackProgress,
  reportPlaybackStarted,
  reportPlaybackStopped,
} from "../jellyfin/client";

const PLAYBACK_REPORTING_INTERVAL_SECONDS = 10;

type VideoPlayerOptions = {
  api: JellyfinApi;
  media: PlaybackSource;
};

function ignoreReportingFailure(promise: Promise<void>) {
  void promise.catch(() => undefined);
}

export function useVideoPlayer({
  api,
  media,
}: VideoPlayerOptions): VideoPlayer {
  const lastPositionSecondsRef = useRef(0);
  const hasReportedStartRef = useRef(false);
  const hasReportedStoppedRef = useRef(false);

  const player = useExpoVideoPlayer(
    {
      metadata: {
        title: media.title,
      },
      uri: media.uri,
    },
    (nextPlayer) => {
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
    reportProgress(false);
  });

  useEventListener(player, "playToEnd", () => {
    reportStoppedOnce(false);
  });

  useEffect(
    () => () => {
      reportStoppedOnce(false);
    },
    [reportStoppedOnce],
  );

  return player;
}
