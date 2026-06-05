import { StyleSheet } from 'react-native';

export const styles = StyleSheet.create({
  container: {
    flex: 1,
    backgroundColor: '#000000',
  },
  scrollContent: {
    flexGrow: 1,
    alignItems: 'center',
    justifyContent: 'center',
    padding: 24,
  },
  content: {
    width: '100%',
    maxWidth: 420,
    gap: 22,
  },
  title: {
    color: '#ffffff',
    fontSize: 48,
    fontWeight: '800',
    letterSpacing: 0,
    textAlign: 'center',
  },
  section: {
    gap: 10,
  },
  label: {
    color: '#ffffff',
    fontSize: 14,
    fontWeight: '800',
  },
  input: {
    backgroundColor: '#ffffff',
    borderRadius: 8,
    borderColor: 'transparent',
    borderWidth: 2,
    color: '#111111',
    fontSize: 16,
    minHeight: 44,
    paddingHorizontal: 12,
    paddingVertical: 10,
  },
  statusRow: {
    alignItems: 'center',
    flexDirection: 'row',
    gap: 10,
  },
  mutedText: {
    color: '#a3a3a3',
    flexShrink: 1,
    fontSize: 14,
  },
  serverDetails: {
    color: '#a3a3a3',
    fontSize: 13,
  },
  userList: {
    gap: 10,
  },
  userRow: {
    alignItems: 'center',
    backgroundColor: '#171717',
    borderColor: '#171717',
    borderRadius: 8,
    borderWidth: 1,
    flexDirection: 'row',
    gap: 12,
    minHeight: 58,
    paddingHorizontal: 12,
    paddingVertical: 10,
  },
  selectedUserRow: {
    borderColor: '#0a84ff',
  },
  focusedControl: {
    borderColor: '#ffffff',
    shadowColor: '#ffffff',
    shadowOffset: { height: 0, width: 0 },
    shadowOpacity: 0.45,
    shadowRadius: 10,
    transform: [{ scale: 1.03 }],
  },
  avatar: {
    alignItems: 'center',
    justifyContent: 'center',
    width: 28,
  },
  avatarText: {
    color: '#ffffff',
    fontSize: 18,
    fontWeight: '700',
  },
  userText: {
    flex: 1,
    gap: 2,
  },
  userName: {
    color: '#ffffff',
    fontSize: 15,
    fontWeight: '700',
  },
  userMeta: {
    color: '#a3a3a3',
    fontSize: 12,
    fontWeight: '600',
  },
  quickConnectPanel: {
    backgroundColor: '#171717',
    borderRadius: 8,
    gap: 12,
    padding: 16,
  },
  playbackPanel: {
    gap: 12,
  },
  videoPlayer: {
    aspectRatio: 16 / 9,
    backgroundColor: '#000000',
    width: '100%',
  },
  videoTitle: {
    color: '#ffffff',
    fontSize: 16,
    fontWeight: '800',
  },
  quickConnectCode: {
    color: '#ffffff',
    fontSize: 38,
    fontWeight: '800',
    letterSpacing: 2,
    textAlign: 'center',
  },
  successText: {
    color: '#34d399',
    fontSize: 18,
    fontWeight: '800',
  },
  messageText: {
    color: '#fbbf24',
    fontSize: 14,
  },
  errorText: {
    color: '#f87171',
    fontSize: 14,
  },
  actions: {
    alignItems: 'center',
    flexDirection: 'row',
    flexWrap: 'wrap',
    gap: 12,
    justifyContent: 'center',
  },
  primaryButton: {
    backgroundColor: '#0a84ff',
    borderColor: 'transparent',
    borderWidth: 2,
    borderRadius: 8,
    paddingHorizontal: 16,
    paddingVertical: 10,
  },
  disabledButton: {
    opacity: 0.45,
  },
  primaryButtonText: {
    color: '#ffffff',
    fontSize: 14,
    fontWeight: '800',
  },
  secondaryButton: {
    backgroundColor: '#2a2a2a',
    borderColor: 'transparent',
    borderWidth: 2,
    borderRadius: 8,
    paddingHorizontal: 14,
    paddingVertical: 10,
  },
  secondaryButtonText: {
    color: '#ffffff',
    fontSize: 14,
    fontWeight: '700',
  },
});
