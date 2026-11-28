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
  // from privacySettings(), or doesn't call privacySettingsSet() on change.
  it('each switch saves', async () => {
    const core = freshStore();
    await draw();

    // The two switches show with the desktop's exact text
    expect(screen.getByText('Friend requests')).toBeTruthy();
    expect(screen.getByText('Let people send you friend requests.')).toBeTruthy();
    expect(screen.getByText('Message requests')).toBeTruthy();
    expect(screen.getByText("Let people who aren't your friends message you.")).toBeTruthy();

    const friendSwitch = screen.getByLabelText('Friend requests');
    const messageSwitch = screen.getByLabelText('Message requests');

    // Both switches start enabled from fake core defaults
    expect(friendSwitch.props.accessibilityState?.checked ?? friendSwitch.props.value).toBe(true);
    expect(messageSwitch.props.accessibilityState?.checked ?? messageSwitch.props.value).toBe(true);

    // Toggle Friend requests off -> saves to core
    await act(async () => {
      await fireEvent.press(friendSwitch);
      await settle();
    });

    const setCalls = core.calls.filter((c) => c.method === 'privacySettingsSet');
    expect(setCalls.length).toBeGreaterThanOrEqual(1);
    expect(setCalls[setCalls.length - 1]?.args[0]).toEqual({
      allowFriendRequests: false,
      allowMessageRequests: true,
    });

    // Toggle Message requests off -> saves to core
    await act(async () => {
      await fireEvent.press(messageSwitch);
      await settle();
    });

    const setCalls2 = core.calls.filter((c) => c.method === 'privacySettingsSet');
    expect(setCalls2[setCalls2.length - 1]?.args[0]).toEqual({
      allowFriendRequests: false,
      allowMessageRequests: false,
    });
  });
});
