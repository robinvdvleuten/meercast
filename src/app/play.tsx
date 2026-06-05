import { type Href, useRouter } from "expo-router";
import { useVideoPlayer, VideoView } from "expo-video";
import { useEffect } from "react";
import { View } from "react-native";

import { useMedia } from "./context/media";
import { useSession } from "./context/session";
import { styles } from "./styles";

const AUTH_ROUTE = "/" as Href;
const PREVIEW_ROUTE = "/preview" as Href;

export default function PlayScreen() {
  const router = useRouter();
  const { current } = useMedia();
  const { session } = useSession();
  const player = useVideoPlayer(
    current
      ? {
          metadata: {
            title: current.title,
          },
          uri: current.uri,
        }
      : null,
    (nextPlayer) => {
      if (current) {
        nextPlayer.play();
      }
    },
  );

  useEffect(() => {
    if (!session) {
      router.replace(AUTH_ROUTE);
      return;
    }

    if (!current) {
      router.replace(PREVIEW_ROUTE);
    }
  }, [current, router, session]);

  if (!session || !current) {
    return <View style={styles.container} />;
  }

  return (
    <View style={styles.container}>
      <VideoView
        accessibilityLabel={`Playing ${current.title}`}
        contentFit="contain"
        nativeControls
        player={player}
        style={styles.fullscreenVideoPlayer}
      />
    </View>
  );
}
