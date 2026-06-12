import { useMemo } from "react";
import { StyleSheet } from "react-native";

import { type Theme, useTheme } from "./theme";

function createStyles(theme: Theme) {
  const { colors, space, radius, font } = theme;

  return StyleSheet.create({
    container: {
      flex: 1,
      backgroundColor: colors.bg,
    },
    scrollContent: {
      flexGrow: 1,
      alignItems: "center",
      justifyContent: "center",
      paddingHorizontal: space.lg,
      paddingVertical: space.xl,
    },
    content: {
      width: "100%",
      maxWidth: theme.maxContentWidth,
      gap: space.lg,
    },
    brandRow: {
      alignItems: "center",
      gap: space.sm,
      marginBottom: space.sm,
    },
    title: {
      color: colors.text,
      fontSize: font.display,
      fontWeight: "800",
      letterSpacing: 0.5,
      textAlign: "center",
    },
    subtitle: {
      color: colors.textMuted,
      fontSize: font.body,
      textAlign: "center",
    },
    section: {
      gap: space.sm,
    },
    label: {
      color: colors.text,
      fontSize: font.label,
      fontWeight: "700",
      textTransform: "uppercase",
      letterSpacing: 0.8,
    },
    input: {
      backgroundColor: colors.surface,
      borderColor: colors.border,
      borderRadius: radius.md,
      borderWidth: 2,
      color: colors.text,
      fontSize: font.subtitle,
      minHeight: theme.controlMinHeight,
      paddingHorizontal: space.md,
      paddingVertical: space.sm,
    },
    inputFocused: {
      borderColor: colors.accent,
    },
    statusRow: {
      alignItems: "center",
      flexDirection: "row",
      gap: space.sm,
    },
    mutedText: {
      color: colors.textMuted,
      flexShrink: 1,
      fontSize: font.body,
    },
    serverDetails: {
      color: colors.textMuted,
      fontSize: font.label,
    },
    userList: {
      gap: space.sm,
    },
    userRow: {
      alignItems: "center",
      backgroundColor: colors.surface,
      borderColor: colors.border,
      borderRadius: radius.md,
      borderWidth: 2,
      flexDirection: "row",
      gap: space.md,
      minHeight: theme.controlMinHeight + 12,
      paddingHorizontal: space.md,
      paddingVertical: space.sm,
    },
    selectedUserRow: {
      borderColor: colors.accent,
      backgroundColor: colors.surfaceElevated,
    },
    focusedControl: {
      borderColor: colors.focusRing,
      shadowColor: colors.focusRing,
      shadowOffset: { height: 0, width: 0 },
      shadowOpacity: 0.45,
      shadowRadius: 12,
      transform: [{ scale: 1.03 }],
    },
    pressed: {
      opacity: 0.7,
    },
    avatar: {
      alignItems: "center",
      justifyContent: "center",
      borderRadius: radius.pill,
      height: theme.device === "tv" ? 52 : 44,
      width: theme.device === "tv" ? 52 : 44,
    },
    avatarText: {
      color: colors.text,
      fontSize: font.subtitle,
      fontWeight: "800",
    },
    userText: {
      flex: 1,
      gap: 2,
    },
    userName: {
      color: colors.text,
      fontSize: font.subtitle,
      fontWeight: "700",
    },
    userMeta: {
      color: colors.textMuted,
      fontSize: font.caption,
      fontWeight: "600",
    },
    selectedBadge: {
      color: colors.accent,
      fontSize: font.subtitle,
      fontWeight: "800",
    },
    quickConnectPanel: {
      backgroundColor: colors.surface,
      borderColor: colors.border,
      borderWidth: 1,
      borderRadius: radius.md,
      gap: space.md,
      padding: space.lg,
    },
    heroBackground: {
      flex: 1,
      backgroundColor: colors.bg,
    },
    heroScrim: {
      position: "absolute",
      top: 0,
      right: 0,
      bottom: 0,
      left: 0,
      backgroundColor: colors.scrim,
    },
    heroOverlay: {
      flex: 1,
      alignItems: "center",
      justifyContent: "center",
      gap: space.lg,
      paddingHorizontal: space.lg,
      paddingVertical: space.xl,
    },
    heroTitle: {
      color: colors.text,
      fontSize: font.display,
      fontWeight: "800",
      letterSpacing: 0.5,
      textAlign: "center",
    },
    previewCard: {
      alignItems: theme.device === "phone" ? "stretch" : "center",
      backgroundColor: colors.overlay,
      borderColor: colors.border,
      borderWidth: 1,
      borderRadius: radius.lg,
      flexDirection: theme.device === "phone" ? "column" : "row",
      gap: space.lg,
      padding: space.lg,
      width: "100%",
      maxWidth: theme.device === "tv" ? 720 : 600,
    },
    previewDetails: {
      flex: theme.device === "phone" ? undefined : 1,
      gap: space.sm,
    },
    previewEyebrow: {
      color: colors.accent,
      fontSize: font.label,
      fontWeight: "800",
      letterSpacing: 1,
      textTransform: "uppercase",
    },
    previewMeta: {
      color: colors.textMuted,
      fontSize: font.label,
      fontWeight: "600",
    },
    previewThumbnail: {
      aspectRatio: 16 / 9,
      backgroundColor: colors.surfaceElevated,
      borderRadius: radius.md,
      width: theme.device === "phone" ? "100%" : theme.thumbnailWidth + 40,
    },
    previewTitle: {
      color: colors.text,
      flexShrink: 1,
      fontSize: font.title,
      fontWeight: "800",
    },
    fullscreenVideoPlayer: {
      flex: 1,
      backgroundColor: "#000000",
      width: "100%",
    },
    upNextTile: {
      position: "absolute",
      right: space.lg,
      bottom: space.lg,
      alignItems: "center",
      backgroundColor: colors.overlay,
      borderColor: colors.border,
      borderRadius: radius.md,
      borderWidth: 1,
      flexDirection: "row",
      gap: space.sm,
      maxWidth: 380,
      minHeight: 80,
      padding: space.sm,
    },
    upNextThumbnail: {
      aspectRatio: 16 / 9,
      backgroundColor: colors.surfaceElevated,
      borderRadius: radius.sm,
      width: theme.device === "tv" ? 120 : 92,
    },
    upNextDetails: {
      flex: 1,
      gap: 3,
      minWidth: 120,
    },
    upNextLabel: {
      color: colors.accent,
      fontSize: font.caption,
      fontWeight: "800",
      letterSpacing: 0.6,
      textTransform: "uppercase",
    },
    upNextTitle: {
      color: colors.text,
      flexShrink: 1,
      fontSize: font.body,
      fontWeight: "800",
    },
    upNextPlayIcon: {
      color: colors.text,
      fontSize: font.heading,
      fontWeight: "800",
    },
    quickConnectCode: {
      color: colors.text,
      fontSize: font.code,
      fontWeight: "800",
      letterSpacing: 6,
      textAlign: "center",
    },
    messageText: {
      color: colors.warning,
      fontSize: font.body,
    },
    errorText: {
      color: colors.danger,
      fontSize: font.body,
    },
    actions: {
      alignItems: "stretch",
      flexDirection: "row",
      flexWrap: "wrap",
      gap: space.sm,
      justifyContent: "center",
    },
    primaryButton: {
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: colors.accent,
      borderColor: "transparent",
      borderWidth: 2,
      borderRadius: radius.pill,
      minHeight: theme.controlMinHeight,
      paddingHorizontal: space.xl,
      paddingVertical: space.sm,
    },
    primaryButtonText: {
      color: colors.text,
      fontSize: font.subtitle,
      fontWeight: "800",
    },
    secondaryButton: {
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: colors.surfaceElevated,
      borderColor: "transparent",
      borderWidth: 2,
      borderRadius: radius.pill,
      minHeight: theme.controlMinHeight,
      paddingHorizontal: space.lg,
      paddingVertical: space.sm,
    },
    secondaryButtonText: {
      color: colors.text,
      fontSize: font.body,
      fontWeight: "700",
    },
    disabledButton: {
      opacity: 0.45,
    },
  });
}

export type AppStyles = ReturnType<typeof createStyles>;

export function useStyles(): AppStyles {
  const theme = useTheme();

  return useMemo(() => createStyles(theme), [theme]);
}
