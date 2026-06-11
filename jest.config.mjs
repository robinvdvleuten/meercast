import jestExpoPreset from "jest-expo/jest-preset.js";

const [expoNodeModulesPattern, ...expoTransformIgnorePatterns] =
  jestExpoPreset.transformIgnorePatterns;
const nodeModulesPattern = expoNodeModulesPattern.replace(
  "native-base))",
  "native-base|@jellyfin/sdk))",
);

export default {
  preset: "jest-expo",
  testMatch: ["**/__tests__/**/*.test.{ts,tsx}"],
  transformIgnorePatterns: [nodeModulesPattern, ...expoTransformIgnorePatterns],
};
