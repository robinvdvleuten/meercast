import { Pressable, type PressableProps, Text } from "react-native";

import { useStyles } from "../styles";

type FocusableButtonProps = Omit<PressableProps, "children" | "style"> & {
  label: string;
  variant?: "primary" | "secondary";
};

/**
 * A TV-focusable action button. Focus and press styling come straight from
 * the Pressable state callback (react-native-tvos exposes `focused` there),
 * so no screen-level focus bookkeeping is needed.
 */
export function FocusableButton({
  label,
  variant = "primary",
  ...pressableProps
}: FocusableButtonProps) {
  const styles = useStyles();
  const isPrimary = variant === "primary";

  return (
    <Pressable
      accessibilityRole="button"
      focusable
      {...pressableProps}
      style={({ focused, pressed }) => [
        isPrimary ? styles.primaryButton : styles.secondaryButton,
        focused ? styles.focusedControl : null,
        pressed ? styles.pressed : null,
      ]}
    >
      <Text
        style={
          isPrimary ? styles.primaryButtonText : styles.secondaryButtonText
        }
      >
        {label}
      </Text>
    </Pressable>
  );
}
