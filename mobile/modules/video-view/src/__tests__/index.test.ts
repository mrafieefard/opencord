// Without the native module (jest, iOS until its task) the phone must still
// run: a tile renders nothing instead of throwing.
import { createElement } from 'react';
import { render } from '@testing-library/react-native';

import * as VideoView from '../index';

describe('@opencord/video-view without its native module', () => {
  it('is not available', () => {
    expect(VideoView.available).toBe(false);
  });

  // Fails if the tile reaches a view manager that isn't there (it throws).
  it('a tile renders nothing', async () => {
    const { toJSON } = await render(createElement(VideoView.VideoTile, { viewId: '7', fit: 'contain' }));
    expect(toJSON()).toBeNull();
  });

  // Fails if the camera's preview reaches a view manager that isn't there.
  it('a camera preview renders nothing', async () => {
    const { toJSON } = await render(createElement(VideoView.CameraPreview, {}));
    expect(toJSON()).toBeNull();
  });

  // Fails if the app going to the background throws where there is no module.
  it('saying the app is in front or not does nothing', () => {
    expect(() => {
      VideoView.setVideoActive(false);
      VideoView.setVideoActive(true);
    }).not.toThrow();
  });

  // Fails if sharing the screen throws, or claims a size, where there is no
  // module: the app must hear null and show nothing started.
  it('sharing the screen prepares nothing', async () => {
    await expect(VideoView.prepareScreenShare()).resolves.toBeNull();
    expect(() => VideoView.cancelScreenShare()).not.toThrow();
    const subscription = VideoView.addScreenBroadcastListener(() => {});
    expect(() => subscription.remove()).not.toThrow();
  });
});
