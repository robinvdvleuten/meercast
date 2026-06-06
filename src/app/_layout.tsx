import { Slot } from "expo-router";

import { MediaProvider } from "../context/media";
import { SessionProvider } from "../context/session";

export default function RootLayout() {
  return (
    <SessionProvider>
      <MediaProvider>
        <Slot />
      </MediaProvider>
    </SessionProvider>
  );
}
