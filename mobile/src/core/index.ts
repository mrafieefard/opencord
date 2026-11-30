// The core this app runs on: NativeCore, or FakeCore with
// EXPO_PUBLIC_FAKE_CORE=1 (screenshots, and running without a server).
import * as PluginArea from '@opencord/plugin-area';

import type { CoreApi } from './api';
import type { BootDeps } from './boot';
import { FakeCore, type Scenario } from './fake/FakeCore';
import { fakeOwnDevicesFor } from './fake/privateWorld';
import { loadIdentity } from './identity';
import { NativeCore } from './native';
import { cacheDir, dataDir } from './paths';

export const fakeMode = process.env.EXPO_PUBLIC_FAKE_CORE === '1';

let current: CoreApi | null = null;

export function getCore(): CoreApi {
  if (current === null) {
    const scenario: Scenario = process.env.EXPO_PUBLIC_FAKE_SCENARIO === 'empty' ? 'empty' : 'default';
    const ownDevices = fakeOwnDevicesFor(process.env.EXPO_PUBLIC_FAKE_OWN_DEVICES);
    current = fakeMode ? new FakeCore({ scenario, live: true, ownDevices }) : NativeCore;
  }
  return current;
}

/** Tests put their own core in place. */
export function setCore(core: CoreApi): void {
  current = core;
}

export function bootDeps(): BootDeps {
  const core = getCore();
  if (core instanceof FakeCore && core.scenario === 'default') {
    return { dataDir: () => '/fake/data', cacheDir: () => '/fake/cache', loadIdentity: async () => core.fakeIdentity(), pluginRenderer: true };
  }
  // The fake core always says it can draw plugins (plugins M4 Task 8).
  return { dataDir, cacheDir, loadIdentity, pluginRenderer: fakeMode || PluginArea.available };
}

export type { CoreApi } from './api';
export { bootCore, type BootResult, type SelfInfo } from './boot';
export {
  describeError,
  describePrivateError,
  errorKind,
  failureSentence,
  refusalSentence,
  type PrivateAction,
  type PrivateErrorContext,
} from './errors';
export { startEventLoop, type EventLoop } from './eventLoop';
export { cacheDir, dataDir, fileUri } from './paths';
export { report, setErrorShower } from './report';
