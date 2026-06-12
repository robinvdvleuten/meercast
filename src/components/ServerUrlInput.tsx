import { memo, useCallback, useState } from "react";
import { TextInput } from "react-native";

import { useStyles } from "../styles";
import { useTheme } from "../theme";

type ServerUrlInputProps = {
  canEdit: boolean;
  onCommit: (serverUrl: string) => void;
  onDraftChange: (serverUrl: string) => void;
  serverUrl: string;
};

export const ServerUrlInput = memo(function ServerUrlInput({
  canEdit,
  onCommit,
  onDraftChange,
  serverUrl,
}: ServerUrlInputProps) {
  const styles = useStyles();
  const { colors } = useTheme();
  const [draftServerUrl, setDraftServerUrl] = useState(serverUrl);
  const [committedUrl, setCommittedUrl] = useState(serverUrl);
  const [isFocused, setIsFocused] = useState(false);

  if (serverUrl !== committedUrl) {
    setDraftServerUrl(serverUrl);
    setCommittedUrl(serverUrl);
  }

  const commitDraft = useCallback(() => {
    onCommit(draftServerUrl);
  }, [draftServerUrl, onCommit]);

  const updateDraft = useCallback(
    (nextServerUrl: string) => {
      setDraftServerUrl(nextServerUrl);
      onDraftChange(nextServerUrl);
    },
    [onDraftChange],
  );

  return (
    <TextInput
      accessibilityLabel="Jellyfin server URL"
      autoCapitalize="none"
      autoComplete="url"
      autoCorrect={false}
      editable={canEdit}
      focusable={canEdit}
      keyboardType="url"
      onBlur={() => {
        setIsFocused(false);
      }}
      onChangeText={updateDraft}
      onEndEditing={commitDraft}
      onFocus={() => {
        setIsFocused(true);
      }}
      onSubmitEditing={commitDraft}
      placeholder="http://jellyfin.local:8096"
      placeholderTextColor={colors.textFaint}
      selectionColor={colors.accent}
      style={[styles.input, isFocused ? styles.inputFocused : null]}
      textContentType="URL"
      value={draftServerUrl}
    />
  );
});
