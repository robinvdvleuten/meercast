// https://docs.expo.dev/guides/using-eslint/
import { defineConfig } from "eslint/config";
import expoConfig from "eslint-config-expo/flat.js";
import eslintPluginPrettierRecommended from "eslint-plugin-prettier/recommended";

export default defineConfig([
  {
    ignores: [".expo/*", "dist/*", "node_modules/*"],
  },
  expoConfig,
  eslintPluginPrettierRecommended,
  {
    rules: {
      "no-console": "error",
      "no-restricted-imports": [
        "error",
        {
          paths: [
            {
              name: "@jellyfin/sdk",
              message:
                "Import the Jellyfin SDK only inside src/jellyfin/. App code uses createClient()/useJellyfinClient().",
            },
          ],
          patterns: [
            {
              group: ["@jellyfin/sdk/*"],
              message: "Keep Jellyfin SDK details behind src/jellyfin/client.ts.",
            },
          ],
        },
      ],
    },
  },
  {
    // logger owns console; tests spy on it
    files: ["src/logger.ts", "**/__tests__/**"],
    rules: { "no-console": "off" },
  },
  {
    files: ["src/jellyfin/**"],
    rules: { "no-restricted-imports": "off" },
  },
]);
