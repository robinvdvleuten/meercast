import { type ErrorBoundaryProps, Slot } from "expo-router";
import { useEffect } from "react";
import { Pressable, Text, View } from "react-native";
import { SafeAreaProvider } from "react-native-safe-area-context";

import { MediaProvider } from "../context/media";
import { SessionProvider } from "../context/session";
import { errorMessage, log } from "../logger";
import { useStyles } from "../styles";

export function ErrorBoundary({ error, retry }: ErrorBoundaryProps) {
  const styles = useStyles();

  useEffect(() => {
    log.error("app.error_boundary", {
      error: errorMessage(error),
    });
  }, [error]);

  return (
    <View style={[styles.container, styles.scrollContent]}>
      <View style={styles.content}>
        <Text style={styles.title}>Meercast</Text>
        <Text style={styles.errorText}>Something went wrong.</Text>
        <Pressable
          accessibilityRole="button"
          focusable
          hasTVPreferredFocus
          onPress={() => {
            void retry();
          }}
          style={styles.primaryButton}
        >
          <Text style={styles.primaryButtonText}>Try again</Text>
        </Pressable>
      </View>
    </View>
  );
}

export default function RootLayout() {
  return (
    <SafeAreaProvider>
      <SessionProvider>
        <MediaProvider>
          <Slot />
        </MediaProvider>
      </SessionProvider>
    </SafeAreaProvider>
  );
}
