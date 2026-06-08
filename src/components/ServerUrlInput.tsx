import { memo, useCallback, useState } from "react";
import { TextInput } from "react-native";

import { styles } from "../styles";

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
  const [draftServerUrl, setDraftServerUrl] = useState(serverUrl);
  const [committedUrl, setCommittedUrl] = useState(serverUrl);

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
      onChangeText={updateDraft}
      onEndEditing={commitDraft}
      onSubmitEditing={commitDraft}
      placeholder="http://jellyfin.local:8096"
      placeholderTextColor="#737373"
      selectionColor="#0a84ff"
      style={styles.input}
      textContentType="URL"
      value={draftServerUrl}
    />
  );
});
