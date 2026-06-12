import jestExpoPreset from "jest-expo/jest-preset.js";

const [expoNodeModulesPattern, ...expoTransformIgnorePatterns] =
  jestExpoPreset.transformIgnorePatterns;
// jest-expo ships an allowlist of node_modules to transform, ending in `))`.
// Append @jellyfin/sdk (ESM) just before that closing group so the patch keeps
// working when the upstream preset adds more packages to the list.
const nodeModulesPattern = expoNodeModulesPattern.replace(
  "))",
  "|@jellyfin/sdk))",
);

export default {
  preset: "jest-expo",
  testMatch: ["**/__tests__/**/*.test.{ts,tsx}"],
  transformIgnorePatterns: [nodeModulesPattern, ...expoTransformIgnorePatterns],
};
