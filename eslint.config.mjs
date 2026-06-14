// https://docs.expo.dev/guides/using-eslint/
import { defineConfig } from "eslint/config";
import expoConfig from "eslint-config-expo/flat.js";
import eslintPluginPrettierRecommended from "eslint-plugin-prettier/recommended";
import testingLibrary from "eslint-plugin-testing-library";
import tseslint from "typescript-eslint";

export default defineConfig([
  {
    ignores: [".expo/*", "dist/*", "node_modules/*"],
  },
  expoConfig,
  eslintPluginPrettierRecommended,
  {
    // Type-aware linting via typescript-eslint; the project service resolves
    // files through tsconfig.json (which includes all .ts/.tsx).
    files: ["**/*.ts", "**/*.tsx"],
    languageOptions: {
      parser: tseslint.parser,
      parserOptions: {
        projectService: true,
        tsconfigRootDir: import.meta.dirname,
      },
    },
    rules: {
      "@typescript-eslint/no-unnecessary-type-assertion": "error",
    },
  },
  {
    files: ["**/__tests__/**"],
    plugins: { "testing-library": testingLibrary },
    rules: {
      "testing-library/await-async-queries": "error",
      "testing-library/await-async-utils": "error",
      "testing-library/no-await-sync-queries": "error",
      "testing-library/no-debugging-utils": "error",
      "testing-library/no-manual-cleanup": "error",
      "testing-library/prefer-find-by": "error",
      "testing-library/prefer-screen-queries": "error",
      "testing-library/no-wait-for-multiple-assertions": "error",
      "testing-library/no-wait-for-side-effects": "error",
    },
  },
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
              message:
                "Keep Jellyfin SDK details behind src/jellyfin/client.ts.",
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
