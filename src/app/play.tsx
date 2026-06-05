import { type Href, useRouter } from "expo-router";
import { VideoView } from "expo-video";
import { useEffect } from "react";
import { View } from "react-native";

import { useMedia } from "./context/media";
import { useSession } from "./context/session";
import { styles } from "./styles";
import type { JellyfinApi, PlaybackSource } from "../jellyfin/client";
import { useVideoPlayer } from "../hooks/useVideoPlayer";

const AUTH_ROUTE = "/" as Href;
const PREVIEW_ROUTE = "/preview" as Href;

export default function PlayScreen() {
  const router = useRouter();
  const { current } = useMedia();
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

  return <PlaybackPlayer api={session.api} media={current} />;
}

function PlaybackPlayer({
  api,
  media,
}: {
  api: JellyfinApi;
  media: PlaybackSource;
}) {
  const player = useVideoPlayer({ api, media });

  return (
    <View style={styles.container}>
      <VideoView
        accessibilityLabel={`Playing ${media.title}`}
        contentFit="contain"
        nativeControls
        player={player}
        style={styles.fullscreenVideoPlayer}
      />
    </View>
  );
}
