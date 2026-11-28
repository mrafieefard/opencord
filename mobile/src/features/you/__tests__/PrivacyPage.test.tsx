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

async function draw() {
  const view = await render(
    <GestureHandlerRootView style={{ flex: 1 }}>
      <PrivacyPage />
    </GestureHandlerRootView>,
  );
  await act(async () => {
    await settle();
  });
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

  // Fails if an unavailable private database leaves switches enabled.
  it('disables switches when privacy settings fail to load', async () => {
    const core = freshStore();
    core.failNext('privacySettings', 'database locked');
    await draw();

    const friendSwitch = screen.getByRole('switch', { name: 'Friend requests' });
    const messageSwitch = screen.getByRole('switch', { name: 'Message requests' });

    expect(friendSwitch.props.accessibilityState).toMatchObject({ disabled: true });
    expect(messageSwitch.props.accessibilityState).toMatchObject({ disabled: true });
  });
});
