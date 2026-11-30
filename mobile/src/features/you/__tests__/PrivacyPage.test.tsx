// Task 9: Privacy settings page.
import { act, cleanup, fireEvent, render, screen } from '@testing-library/react-native';
import { GestureHandlerRootView } from 'react-native-gesture-handler';

import { PrivacyPage } from '@/features/you/PrivacyPage';
import { freshStore, settle } from '@/test/store';

const mockPush = jest.fn();
jest.mock('expo-router', () => ({
  useRouter: () => ({ push: mockPush }),
  useNavigation: () => ({ setOptions: jest.fn(), addListener: jest.fn(() => () => {}) }),
  useFocusEffect: (cb: () => void) => cb(),
}));

async function draw(settleAfter = true) {
  const view = await render(
    <GestureHandlerRootView style={{ flex: 1 }}>
      <PrivacyPage />
    </GestureHandlerRootView>,
  );
  if (settleAfter) {
    await act(async () => {
      await settle();
    });
  }
  return view;
}

describe('PrivacyPage', () => {
  beforeEach(() => {
    freshStore();
    jest.clearAllMocks();
  });

  afterEach(() => {
    cleanup();
  });

  // Fails if either switch is missing, uses the wrong copy, doesn't load
  // from privacySettings(), calls privacySettingsSet() more or less than
  // once per tap, or doesn't pass the right payload.
  it('each switch saves', async () => {
    const core = freshStore();
    await draw();

    // The two switches show with the desktop's exact text
    expect(screen.getByText('Friend requests')).toBeTruthy();
    expect(screen.getByText('Let people send you friend requests.')).toBeTruthy();
    expect(screen.getByText('Message requests')).toBeTruthy();
    expect(screen.getByText("Let people who aren't your friends message you.")).toBeTruthy();

    const friendSwitch = screen.getByRole('switch', { name: 'Friend requests' });
    const messageSwitch = screen.getByRole('switch', { name: 'Message requests' });

    // Both switches start enabled from fake core defaults
    expect(friendSwitch.props.accessibilityState).toMatchObject({ checked: true });
    expect(messageSwitch.props.accessibilityState).toMatchObject({ checked: true });

    // Toggle Friend requests off -> saves to core exactly once
    await act(async () => {
      await fireEvent.press(friendSwitch);
      await settle();
    });

    const setCalls = core.calls.filter((c) => c.method === 'privacySettingsSet');
    expect(setCalls.length).toBe(1);
    expect(setCalls[0]?.args[0]).toEqual({
      allowFriendRequests: false,
      allowMessageRequests: true,
    });

    // Toggle Message requests off -> saves to core exactly once
    await act(async () => {
      await fireEvent.press(messageSwitch);
      await settle();
    });

    const setCalls2 = core.calls.filter((c) => c.method === 'privacySettingsSet');
    expect(setCalls2.length).toBe(2);
    expect(setCalls2[1]?.args[0]).toEqual({
      allowFriendRequests: false,
      allowMessageRequests: false,
    });
  });

  // Fails if a failed save leaves the switch showing the unsaved value.
  it('rolls back on save failure', async () => {
    const core = freshStore();
    core.failNext('privacySettingsSet', 'network down');
    await draw();

    const friendSwitch = screen.getByRole('switch', { name: 'Friend requests' });
    expect(friendSwitch.props.accessibilityState).toMatchObject({ checked: true });

    await act(async () => {
      await fireEvent.press(friendSwitch);
      await settle();
    });

    // Reverted back to true
    expect(friendSwitch.props.accessibilityState).toMatchObject({ checked: true });
  });

  // Fails if an unavailable private database leaves switches enabled or doesn't report.
  it('disables switches and reports when privacy settings fail to load', async () => {
    const warnSpy = jest.spyOn(console, 'warn').mockImplementation(() => {});
    const core = freshStore();
    core.failNext('privacySettings', 'database locked');
    await draw();

    const friendSwitch = screen.getByRole('switch', { name: 'Friend requests' });
    const messageSwitch = screen.getByRole('switch', { name: 'Message requests' });

    expect(friendSwitch.props.accessibilityState).toMatchObject({ disabled: true });
    expect(messageSwitch.props.accessibilityState).toMatchObject({ disabled: true });
    expect(warnSpy).toHaveBeenCalledWith(expect.stringMatching(/load privacy settings failed:/));
    warnSpy.mockRestore();
  });

  // Fails if switches are enabled before privacy settings have loaded.
  it('switches start disabled until loaded', async () => {
    const core = freshStore();
    let resolveSettings!: (val: { allowFriendRequests: boolean; allowMessageRequests: boolean }) => void;
    jest.spyOn(core, 'privacySettings').mockImplementation(
      () =>
        new Promise((resolve) => {
          resolveSettings = resolve;
        }),
    );
    await draw(false);

    const friendSwitch = screen.getByRole('switch', { name: 'Friend requests' });
    const messageSwitch = screen.getByRole('switch', { name: 'Message requests' });

    expect(friendSwitch.props.accessibilityState).toMatchObject({ disabled: true });
    expect(messageSwitch.props.accessibilityState).toMatchObject({ disabled: true });

    await act(async () => {
      resolveSettings({ allowFriendRequests: true, allowMessageRequests: true });
      await settle();
    });

    expect(friendSwitch.props.accessibilityState).toMatchObject({ disabled: false });
    expect(messageSwitch.props.accessibilityState).toMatchObject({ disabled: false });
  });

  // Fails if a rollback on one switch reverts changes from a different switch.
  it('rolls back only the failed switch, keeping other changes', async () => {
    const warnSpy = jest.spyOn(console, 'warn').mockImplementation(() => {});
    const core = freshStore();
    await draw();

    const friendSwitch = screen.getByRole('switch', { name: 'Friend requests' });
    const messageSwitch = screen.getByRole('switch', { name: 'Message requests' });

    // Friend requests succeeds: toggled off
    await act(async () => {
      await fireEvent.press(friendSwitch);
      await settle();
    });
    expect(friendSwitch.props.accessibilityState).toMatchObject({ checked: false });

    // Next save fails: Message requests toggled off, but rejects
    core.failNext('privacySettingsSet', 'network error');
    await act(async () => {
      await fireEvent.press(messageSwitch);
      await settle();
    });

    // Message requests reverted back to true, but Friend requests remains false
    expect(messageSwitch.props.accessibilityState).toMatchObject({ checked: true });
    expect(friendSwitch.props.accessibilityState).toMatchObject({ checked: false });
    expect(warnSpy).toHaveBeenCalledWith(expect.stringMatching(/save privacy settings failed:/));
    warnSpy.mockRestore();
  });
});
