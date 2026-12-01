// Phone P6, Task 5: a plugin's settings, one row per field kind.
import { act, fireEvent, render, screen } from '@testing-library/react-native';
import type { ReactElement } from 'react';
import { GestureHandlerRootView } from 'react-native-gesture-handler';
import { ConnectionRecord, MobileEvent, PluginConfigKind } from '@opencord/core-native';

import { startEventLoop, type EventLoop } from '@/core';
import type { FakeCore } from '@/core/fake/FakeCore';
import { TICKETS } from '@/core/fake/pluginsFake';
import { CHANNELS, NIGHT_OWLS, SELF_ID, snapshot } from '@/core/fake/world';
import { loadPlugins } from '@/state/actions/plugins';
import { onEvents } from '@/state/store';
import { freshStore, settle } from '@/test/store';

import { PluginPage } from '../PluginPage';
import { configProblem, configToSend, initialConfig, missingRequired } from '../configModel';

const mockNavigation = { setOptions: jest.fn(), addListener: jest.fn(() => () => {}) };
jest.mock('expo-router', () => ({
  router: { push: jest.fn(), back: jest.fn(), replace: jest.fn(), dismissTo: jest.fn(), canGoBack: jest.fn(() => true) },
  useNavigation: () => mockNavigation,
}));

let core: FakeCore;
let loop: EventLoop;

async function draw(element: ReactElement) {
  await act(async () => {
    render(<GestureHandlerRootView style={{ flex: 1 }}>{element}</GestureHandlerRootView>);
  });
}

async function flush() {
  await act(async () => {
    await settle();
  });
}

async function open() {
  core = freshStore();
  loop = startEventLoop(core, onEvents);
  onEvents([
    new MobileEvent.Connection({ serverKey: NIGHT_OWLS, state: new ConnectionRecord.Connected() }),
    new MobileEvent.Ready({ snapshot: snapshot(NIGHT_OWLS) }),
  ]);
  await flush();
  await draw(<PluginPage serverKey={NIGHT_OWLS} pluginId={TICKETS} />);
  await flush();
}

const callsOf = (method: string) => core.calls.filter((call) => call.method === method).map((call) => call.args);
const pick = (label: string, key: string) => fireEvent(screen.getByTestId(`settings-choice-${label}`), 'action', key);

beforeEach(() => jest.clearAllMocks());
afterEach(() => {
  loop.stop();
  core.eventsAttach();
});

describe('the settings of Tickets', () => {
  // Review Focus 3: fails if a secret's text is shown, or saving another field resends it.
  it("a secret isn't resent when other fields save", async () => {
    await open();
    expect(screen.getByText('••••••')).toBeTruthy();
    expect(screen.queryByText('sk-live-123')).toBeNull();
    await fireEvent.changeText(screen.getByLabelText('Title *'), 'Desk');
    await fireEvent.press(screen.getByText('Save'));
    await flush();
    const sent = callsOf('setPluginConfig')[0]?.[2] as { key: string }[];
    expect(sent.map((value) => value.key)).toEqual(['title']);
    expect(core.plugins.secret(NIGHT_OWLS, TICKETS, 'token')).toBe('sk-live-123');
    expect(screen.getByText('••••••')).toBeTruthy();
  });

  // Fails if Replace doesn't let a new secret be typed and sent, hidden while typed, and dropped once saved.
  it('replaces a secret', async () => {
    await open();
    await fireEvent.press(screen.getByText('Replace'));
    const field = screen.getByLabelText('API token *');
    expect(field.props.secureTextEntry).toBe(true);
    await fireEvent.changeText(field, 'sk-new');
    await fireEvent.press(screen.getByText('Save'));
    await flush();
    expect(callsOf('setPluginConfig')[0]?.[2]).toEqual([{ key: 'token', value: 'sk-new', hasValue: true }]);
    expect(core.plugins.secret(NIGHT_OWLS, TICKETS, 'token')).toBe('sk-new');
    expect(screen.queryByDisplayValue('sk-new')).toBeNull();
    expect(screen.getByText('••••••')).toBeTruthy();
  });

  // Fails if nothing changed can be saved, or a cleared required field can.
  it('required fields block save', async () => {
    await open();
    expect(screen.getByText('Save').props.accessibilityState?.disabled ?? screen.getByRole('button', { name: 'Save' }).props.accessibilityState?.disabled).toBeTruthy();
    await fireEvent.changeText(screen.getByLabelText('Title *'), '');
    expect(screen.getByText('Title is required')).toBeTruthy();
    await fireEvent.press(screen.getByText('Save'));
    expect(callsOf('setPluginConfig')).toEqual([]);
  });

  // Fails if a number that isn't one can be saved, or doesn't say so in the desktop's words.
  it('a bad number says so and blocks save', async () => {
    await open();
    await fireEvent.changeText(screen.getByLabelText('Open limit'), '12x');
    expect(screen.getByText('Must be a valid number')).toBeTruthy();
    await fireEvent.press(screen.getByText('Save'));
    expect(callsOf('setPluginConfig')).toEqual([]);
  });

  // Fails if any of the eight kinds doesn't render, or doesn't save the value the core expects.
  it('each kind renders and saves', async () => {
    await open();
    expect(screen.getByLabelText('Title *')).toBeTruthy();
    expect(screen.getByText('API token *')).toBeTruthy();
    await fireEvent.changeText(screen.getByLabelText('Open limit'), '7');
    await fireEvent.press(screen.getByRole('switch', { name: 'Notify' }));
    await pick('Mode', 'relaxed');
    const roleId = snapshot(NIGHT_OWLS).roles[0]?.id ?? '';
    await pick('Staff role', roleId);
    await pick('Ticket channel', CHANNELS.general);
    await pick('Owner', SELF_ID);
    await fireEvent.press(screen.getByText('Save'));
    await flush();
    expect(callsOf('setPluginConfig')[0]?.[2]).toEqual([
      { key: 'limit', value: '7', hasValue: true },
      { key: 'notify', value: 'true', hasValue: true },
      { key: 'mode', value: 'relaxed', hasValue: true },
      { key: 'staff', value: roleId, hasValue: true },
      { key: 'room', value: CHANNELS.general, hasValue: true },
      { key: 'owner', value: SELF_ID, hasValue: true },
    ]);
  });
});

describe('the settings model', () => {

  // Fails if an unset Role shows as set, or a required Role left unset isn't named.
  it('names the first required field left empty', async () => {
    await open();
    await loadPlugins(NIGHT_OWLS);
    const [record] = await core.fetchPlugins(NIGHT_OWLS);
    if (!record) throw new Error('no plugin');
    const fields = [...record.configFields, { key: 'r', label: 'Role', kind: PluginConfigKind.Role, choices: [], required: true }];
    const values = initialConfig({ configFields: fields, config: record.config });
    expect(missingRequired(fields, values, () => true)?.key).toBe('r');
    expect(missingRequired(fields, { ...values, r: '1' }, () => true)).toBeNull();
    // A required secret with nothing stored and nothing typed.
    expect(missingRequired(fields, { ...values, r: '1' }, () => false)?.key).toBe('token');
    expect(configProblem(fields, { ...values, limit: 'abc' })).toBe('Open limit must be a valid number');
    expect(configToSend(fields, values, values)).toEqual([]);
  });
});
