import { Redirect, useRouter } from "expo-router";
import { StatusBar } from "expo-status-bar";
import { useEffect, useState } from "react";
import {
  ActivityIndicator,
  Image,
  ImageBackground,
  Pressable,
  Text,
  View,
} from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { useMedia } from "../context/media";
import { useSession } from "../context/session";
import { useJellyfinClient } from "../hooks/useJellyfinClient";
import { useStyles } from "../styles";
import { useTheme } from "../theme";
import { errorMessage, log } from "../logger";

const AUTH_ROUTE = "/";
const PLAY_ROUTE = "/play";

export default function PreviewScreen() {
  const router = useRouter();
  const styles = useStyles();
  const { colors, space } = useTheme();
  const insets = useSafeAreaInsets();
  const { clearCurrent, current, setCurrent } = useMedia();
  const {
    clearActiveSession,
    clearAllSessions,
    queue,
    session,
    status: sessionStatus,
  } = useSession();
  const client = useJellyfinClient();
  const currentItemId = current?.itemId;
  const [focusedControl, setFocusedControl] = useState<string | null>(null);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [shuffleExcludedItemIds, setShuffleExcludedItemIds] = useState<
    string[]
  >([]);
  const [shuffleExcludedSeriesIds, setShuffleExcludedSeriesIds] = useState<
    string[]
  >([]);
  const [isShuffling, setIsShuffling] = useState(false);
  const isReady = Boolean(current);
  const isLoading = !isReady && loadError === null;
  const playButtonLabel =
    current && current.resumePositionSeconds > 0 ? "Resume" : "Play";
  const shuffleButtonLabel = isShuffling ? "Shuffling..." : "Shuffle";

  useEffect(() => {
    if (sessionStatus === "loading") {
      return;
    }

    if (!session || !client) {
      log.warn("preview.redirect_missing_session");
      return;
    }

    if (currentItemId) {
      return;
    }

    let isCurrent = true;
    const activeSession = session;
    const activeClient = client;

    async function loadMeercastVideo() {
      setLoadError(null);
      log.info("preview.media_lookup_started", {
        lastActiveItemId: queue.lastActiveItemId,
        recentSeriesIds: queue.recentCompletedSeriesIds,
        userId: activeSession.user.Id,
      });

      try {
        const media = await activeClient.getStartupMedia({
          lastActiveItemId: queue.lastActiveItemId,
          recentSeriesIds: queue.recentCompletedSeriesIds,
        });

        if (isCurrent) {
          setCurrent(media);
          log.info("preview.media_lookup_succeeded", {
            itemId: media.itemId,
            seriesId: media.seriesId,
          });
        }
      } catch (error) {
        if (isCurrent) {
          clearCurrent();
          log.error("preview.media_lookup_failed", {
            error: errorMessage(error),
            userId: activeSession.user.Id,
          });
          setLoadError(
            errorMessage(error, "Unable to load the meercast video."),
          );
        }
      }
    }

    void loadMeercastVideo();

    return () => {
      isCurrent = false;
    };
  }, [
    clearCurrent,
    client,
    currentItemId,
    queue.lastActiveItemId,
    queue.recentCompletedSeriesIds,
    session,
    sessionStatus,
    setCurrent,
  ]);

  const changeServer = async () => {
    log.info("preview.change_server");
    clearCurrent();
    await clearAllSessions();
    router.replace(AUTH_ROUTE);
  };

  const switchUser = async () => {
    log.info("preview.switch_user");
    clearCurrent();
    await clearActiveSession();
    router.replace(AUTH_ROUTE);
  };

  const shuffleMedia = async () => {
    if (!client || !current || isShuffling) {
      return;
    }

    setIsShuffling(true);
    setLoadError(null);
    const excludedItemIds = prependUnique(
      current.itemId,
      shuffleExcludedItemIds,
    );
    const excludedSeriesIds = current.seriesId
      ? prependUnique(current.seriesId, shuffleExcludedSeriesIds)
      : shuffleExcludedSeriesIds;
    log.info("preview.shuffle_pressed", {
      excludedItemCount: excludedItemIds.length,
      excludedSeriesCount: excludedSeriesIds.length,
      itemId: current.itemId,
      seriesId: current.seriesId,
    });

    try {
      const nextMedia = await client.getRankedNextMedia(current, {
        excludeItemIds: excludedItemIds,
        excludeSeriesIds: excludedSeriesIds,
        recentSeriesIds: queue.recentCompletedSeriesIds,
      });

      if (!nextMedia) {
        log.info("preview.shuffle_empty", {
          excludedItemCount: excludedItemIds.length,
          excludedSeriesCount: excludedSeriesIds.length,
          itemId: current.itemId,
          seriesId: current.seriesId,
        });
        setLoadError("No other meercast video found.");
        return;
      }

      setShuffleExcludedItemIds(excludedItemIds);
      setShuffleExcludedSeriesIds(excludedSeriesIds);
      setCurrent(nextMedia);
      log.info("preview.shuffle_succeeded", {
        itemId: nextMedia.itemId,
        seriesId: nextMedia.seriesId,
      });
    } catch (error) {
      log.error("preview.shuffle_failed", {
        error: errorMessage(error),
        itemId: current.itemId,
        seriesId: current.seriesId,
      });
      setLoadError(errorMessage(error, "Unable to shuffle meercast video."));
    } finally {
      setIsShuffling(false);
    }
  };

  if (sessionStatus !== "loading" && (!session || !client)) {
    return <Redirect href={AUTH_ROUTE} />;
  }

  const content = (
    <View
      style={[
        styles.heroOverlay,
        {
          paddingTop: space.xl + insets.top,
          paddingBottom: space.xl + insets.bottom,
          paddingLeft: space.lg + insets.left,
          paddingRight: space.lg + insets.right,
        },
      ]}
    >
      <Text style={styles.heroTitle}>Meercast</Text>

      <View style={styles.previewCard}>
        {isLoading ? (
          <View style={styles.statusRow}>
            <ActivityIndicator color={colors.accent} />
            <Text style={styles.mutedText}>Loading meercast video...</Text>
          </View>
        ) : null}

        {loadError !== null ? (
          <Text style={styles.errorText}>{loadError}</Text>
        ) : null}

        {current ? (
          <>
            {current.thumbnailUri ? (
              <Image
                accessibilityLabel={`${current.title} thumbnail`}
                source={{ uri: current.thumbnailUri }}
                style={styles.previewThumbnail}
              />
            ) : null}
            <View style={styles.previewDetails}>
              {current.seriesName ? (
                <Text style={styles.previewEyebrow}>{current.seriesName}</Text>
              ) : null}
              <Text style={styles.previewTitle}>{current.title}</Text>
              {current.runtimeLabel ? (
                <Text style={styles.previewMeta}>{current.runtimeLabel}</Text>
              ) : null}
            </View>
          </>
        ) : null}
      </View>

      <View style={styles.actions}>
        {current ? (
          <Pressable
            accessibilityRole="button"
            focusable
            hasTVPreferredFocus
            onBlur={() => {
              setFocusedControl((currentFocus) =>
                currentFocus === "play" ? null : currentFocus,
              );
            }}
            onFocus={() => {
              setFocusedControl("play");
            }}
            onPress={() => {
              log.info("preview.play_pressed", {
                itemId: current.itemId,
                seriesId: current.seriesId,
              });
              router.push(PLAY_ROUTE);
            }}
            style={({ pressed }) => [
              styles.primaryButton,
              focusedControl === "play" ? styles.focusedControl : null,
              pressed ? styles.pressed : null,
            ]}
          >
            <Text style={styles.primaryButtonText}>{playButtonLabel}</Text>
          </Pressable>
        ) : null}

        {current && client ? (
          <Pressable
            accessibilityRole="button"
            accessibilityState={{ disabled: isShuffling }}
            disabled={isShuffling}
            focusable
            onBlur={() => {
              setFocusedControl((currentFocus) =>
                currentFocus === "shuffle" ? null : currentFocus,
              );
            }}
            onFocus={() => {
              setFocusedControl("shuffle");
            }}
            onPress={shuffleMedia}
            style={({ pressed }) => [
              styles.secondaryButton,
              focusedControl === "shuffle" ? styles.focusedControl : null,
              pressed ? styles.pressed : null,
            ]}
          >
            <Text style={styles.secondaryButtonText}>{shuffleButtonLabel}</Text>
          </Pressable>
        ) : null}

        <Pressable
          accessibilityRole="button"
          focusable
          onBlur={() => {
            setFocusedControl((currentFocus) =>
              currentFocus === "switch-user" ? null : currentFocus,
            );
          }}
          onFocus={() => {
            setFocusedControl("switch-user");
          }}
          onPress={switchUser}
          style={({ pressed }) => [
            styles.secondaryButton,
            focusedControl === "switch-user" ? styles.focusedControl : null,
            pressed ? styles.pressed : null,
          ]}
        >
          <Text style={styles.secondaryButtonText}>Switch user</Text>
        </Pressable>

        <Pressable
          accessibilityRole="button"
          focusable
          onBlur={() => {
            setFocusedControl((currentFocus) =>
              currentFocus === "change-server" ? null : currentFocus,
            );
          }}
          onFocus={() => {
            setFocusedControl("change-server");
          }}
          onPress={changeServer}
          style={({ pressed }) => [
            styles.secondaryButton,
            focusedControl === "change-server" ? styles.focusedControl : null,
            pressed ? styles.pressed : null,
          ]}
        >
          <Text style={styles.secondaryButtonText}>Change server</Text>
        </Pressable>
      </View>
      <StatusBar style="light" />
    </View>
  );

  if (current?.backdropUri) {
    return (
      <ImageBackground
        accessibilityLabel="Show backdrop"
        resizeMode="cover"
        source={{ uri: current.backdropUri }}
        style={styles.heroBackground}
      >
        <View style={styles.heroScrim} />
        {content}
      </ImageBackground>
    );
  }

  return <View style={styles.heroBackground}>{content}</View>;
}

function prependUnique(value: string, values: readonly string[]): string[] {
  return [value, ...values.filter((existingValue) => existingValue !== value)];
}
