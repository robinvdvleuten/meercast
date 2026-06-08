import { type ErrorBoundaryProps, Slot } from "expo-router";
import { useEffect } from "react";
import { Pressable, Text, View } from "react-native";

import { MediaProvider } from "../context/media";
import { SessionProvider } from "../context/session";
import { errorMessage, log } from "../logger";
import { styles } from "../styles";

export function ErrorBoundary({ error, retry }: ErrorBoundaryProps) {
  useEffect(() => {
    log.error("app.error_boundary", {
      error: errorMessage(error),
    });
  }, [error]);

  return (
    <View style={styles.container}>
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
    <SessionProvider>
      <MediaProvider>
        <Slot />
      </MediaProvider>
    </SessionProvider>
  );
}
