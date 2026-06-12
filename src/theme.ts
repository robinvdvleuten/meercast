import { useMemo } from "react";
import { Platform, useWindowDimensions } from "react-native";

export type DeviceClass = "phone" | "tablet" | "tv";

export type Theme = {
  device: DeviceClass;
  isTV: boolean;
  colors: {
    bg: string;
    surface: string;
    surfaceElevated: string;
    border: string;
    accent: string;
    accentPressed: string;
    text: string;
    textMuted: string;
    textFaint: string;
    success: string;
    warning: string;
    danger: string;
    focusRing: string;
    scrim: string;
    overlay: string;
  };
  space: {
    xs: number;
    sm: number;
    md: number;
    lg: number;
    xl: number;
    xxl: number;
  };
  radius: {
    sm: number;
    md: number;
    lg: number;
    pill: number;
  };
  font: {
    display: number;
    title: number;
    heading: number;
    subtitle: number;
    body: number;
    label: number;
    caption: number;
    code: number;
  };
  maxContentWidth: number;
  controlMinHeight: number;
  thumbnailWidth: number;
};

const palette = {
  bg: "#08080a",
  surface: "#17171b",
  surfaceElevated: "#212128",
  border: "#2c2c34",
  accent: "#0a84ff",
  accentPressed: "#0066d6",
  text: "#ffffff",
  textMuted: "#9c9ca6",
  textFaint: "#6c6c76",
  success: "#34d399",
  warning: "#fbbf24",
  danger: "#ff6b6b",
  focusRing: "#ffffff",
  scrim: "rgba(8, 8, 10, 0.62)",
  overlay: "rgba(8, 8, 10, 0.78)",
};

function buildTheme(device: DeviceClass): Theme {
  const fontScale = device === "tv" ? 1.4 : device === "tablet" ? 1.12 : 1;
  const spaceScale = device === "tv" ? 1.5 : device === "tablet" ? 1.2 : 1;
  const f = (size: number) => Math.round(size * fontScale);
  const s = (size: number) => Math.round(size * spaceScale);

  return {
    device,
    isTV: device === "tv",
    colors: palette,
    space: {
      xs: s(4),
      sm: s(8),
      md: s(16),
      lg: s(24),
      xl: s(32),
      xxl: s(48),
    },
    radius: {
      sm: 8,
      md: 14,
      lg: 22,
      pill: 999,
    },
    font: {
      display: f(40),
      title: f(28),
      heading: f(22),
      subtitle: f(17),
      body: f(15),
      label: f(13),
      caption: f(12),
      code: f(34),
    },
    maxContentWidth: device === "tv" ? 600 : device === "tablet" ? 540 : 480,
    controlMinHeight: device === "phone" ? 50 : device === "tablet" ? 54 : 60,
    thumbnailWidth: device === "tv" ? 220 : device === "tablet" ? 180 : 150,
  };
}

export function useTheme(): Theme {
  const { width, height } = useWindowDimensions();
  // Classify by the smaller edge so the device class is stable across rotation.
  const minEdge = Math.min(width, height);
  const device: DeviceClass = Platform.isTV
    ? "tv"
    : minEdge >= 600
      ? "tablet"
      : "phone";

  return useMemo(() => buildTheme(device), [device]);
}

const AVATAR_COLORS = [
  "#0a84ff",
  "#ff375f",
  "#ff9f0a",
  "#30d158",
  "#bf5af2",
  "#64d2ff",
  "#ffd60a",
  "#5e5ce6",
];

/** Deterministic accent colour for a user's avatar, derived from their name. */
export function avatarColor(name: string | null | undefined): string {
  const key = name && name.length > 0 ? name : "?";
  let hash = 0;
  for (let index = 0; index < key.length; index += 1) {
    hash = (hash * 31 + key.charCodeAt(index)) | 0;
  }

  return AVATAR_COLORS[Math.abs(hash) % AVATAR_COLORS.length];
}

/** Up to two uppercase initials for a display name. */
export function avatarInitials(name: string | null | undefined): string {
  const trimmed = (name ?? "").trim();
  if (!trimmed) {
    return "?";
  }

  const parts = trimmed.split(/\s+/);
  const first = parts[0]?.charAt(0) ?? "";
  const last =
    parts.length > 1 ? (parts[parts.length - 1]?.charAt(0) ?? "") : "";

  return (first + last).toUpperCase();
}
