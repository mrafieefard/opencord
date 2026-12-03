// Fails if one screen unmounting drops what another screen still wants (the call sheet and the channel page both show the call).
import { render } from '@testing-library/react-native';

import type { FakeCore } from '@/core/fake/FakeCore';
import { freshStore } from '@/test/store';

import { forgetVideoWants, useVideoWants } from '../videoWants';

let core: FakeCore;

function Wants({ owner }: { owner: string }) {
  useVideoWants(owner, [{ trackId: 't1', width: 100, height: 100, visible: true }]);
  return null;
}

beforeEach(() => {
  forgetVideoWants();
  core = freshStore();
});

it("an owner leaving keeps the other owner wants", async () => {
  await render(<Wants owner="call:a" />);
  const second = await render(<Wants owner="call:b" />);
  await second.unmount();
  const last = [...core.calls].reverse().find((call) => call.method === 'videoSetWants');
  expect((last?.args[0] as { trackId: string }[]).map((want) => want.trackId)).toEqual(['t1']);
});
