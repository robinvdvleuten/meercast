import { type Href, useRouter } from "expo-router";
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

import { useMedia } from "../context/media";
import { useSession } from "../context/session";
import { useJellyfinClient } from "../hooks/useJellyfinClient";
import { styles } from "../styles";
import { errorMessage, log } from "../logger";

const AUTH_ROUTE = "/" as Href;
const PLAY_ROUTE = "/play" as Href;

type PreviewState =
  | { status: "loading" }
  | { message: string; status: "failed" }
  | { status: "ready" };

export default function PreviewScreen() {
  const router = useRouter();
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
  const [previewState, setPreviewState] = useState<PreviewState>({
    status: "loading",
  });
  const isReady = Boolean(current);

  useEffect(() => {
    if (sessionStatus === "loading") {
      return;
    }

    if (!session || !client) {
      clearCurrent();
      log.warn("preview.redirect_missing_session");
      router.replace(AUTH_ROUTE);
      return;
    }

    if (currentItemId) {
      return;
    }

    let isCurrent = true;
    const activeSession = session;
    const activeClient = client;

    async function loadMeercastVideo() {
      setPreviewState({ status: "loading" });
      log.info("preview.media_lookup_started", {
        excludedSeriesId: queue.lastCompletedSeriesId,
        lastActiveItemId: queue.lastActiveItemId,
        userId: activeSession.user.Id,
      });

      try {
        const media = await activeClient.getStartupMedia({
          excludedSeriesId: queue.lastCompletedSeriesId,
          lastActiveItemId: queue.lastActiveItemId,
        });

        if (isCurrent) {
          setCurrent(media);
          setPreviewState({ status: "ready" });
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
          setPreviewState({
            message:
              error instanceof Error
                ? error.message
                : "Unable to load the meercast video.",
            status: "failed",
          });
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
    queue.lastCompletedSeriesId,
    router,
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

  const content = (
    <View style={styles.heroOverlay}>
      <Text style={styles.heroTitle}>Meercast</Text>

      <View style={styles.previewCard}>
        {!isReady && previewState.status === "loading" ? (
          <View style={styles.statusRow}>
            <ActivityIndicator color="#ffffff" />
            <Text style={styles.mutedText}>Loading meercast video...</Text>
          </View>
        ) : null}

        {!isReady && previewState.status === "failed" ? (
          <Text style={styles.errorText}>{previewState.message}</Text>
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
                <Text style={styles.previewMeta}>{current.seriesName}</Text>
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
            style={[
              styles.primaryButton,
              focusedControl === "play" ? styles.focusedControl : null,
            ]}
          >
            <Text style={styles.primaryButtonText}>Play</Text>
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
          style={[
            styles.secondaryButton,
            focusedControl === "switch-user" ? styles.focusedControl : null,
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
          style={[
            styles.secondaryButton,
            focusedControl === "change-server" ? styles.focusedControl : null,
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
        {content}
      </ImageBackground>
    );
  }

  return <View style={styles.heroBackground}>{content}</View>;
}
