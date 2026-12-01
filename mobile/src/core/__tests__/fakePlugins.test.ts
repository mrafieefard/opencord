import { MobileEvent, PluginLogLevel, PluginState } from '@opencord/core-native';

import { FakeCore } from '../fake/FakeCore';
import { BIG_PACKAGE, BOARD, TICKETS } from '../fake/pluginsFake';
import { NIGHT_OWLS } from '../fake/world';

async function drain(core: FakeCore): Promise<MobileEvent[]> {
  const generation = core.eventsAttach();
  const seen: MobileEvent[] = [];
  for (;;) {
    const batch = await Promise.race([core.nextEvents(generation, 256), new Promise<MobileEvent[]>((resolve) => setTimeout(() => resolve([]), 0))]);
    if (batch.length === 0) return seen;
    seen.push(...batch);
  }
}

describe('FakeCore plugin management', () => {
  // Fails if the fake lists anything but a running and a crashed plugin.
  it('has two installed plugins', async () => {
    const core = new FakeCore();
    const plugins = await core.fetchPlugins(NIGHT_OWLS);
    expect(plugins.map((plugin) => [plugin.name, plugin.state])).toEqual([
      ['Tickets', PluginState.Running],
      ['Board', PluginState.Crashed],
    ]);
  });

  // Fails if a picked package doesn't become a review, or confirming it doesn't install the plugin and clear the review.
  it("the fake's review installs", async () => {
    const core = new FakeCore();
    const review = await core.uploadPluginPackageFile(NIGHT_OWLS, '/files/dice.zip');
    expect(await core.fetchPluginReviews(NIGHT_OWLS)).toHaveLength(1);
    const plugin = await core.confirmPluginReview(NIGHT_OWLS, review.reviewId, ['messages.send'], [], true);
    expect(plugin.permissions[0]?.granted).toBe(true);
    expect(await core.fetchPluginReviews(NIGHT_OWLS)).toHaveLength(0);
    expect((await core.fetchPlugins(NIGHT_OWLS)).map((entry) => entry.name)).toContain('Dice');
    const events = await drain(core);
    expect(events.some(MobileEvent.PluginReviewRemoved.instanceOf)).toBe(true);
    expect(events.some(MobileEvent.PluginUpserted.instanceOf)).toBe(true);
  });

  // Fails if a licence that needs accepting installs without it.
  it('refuses to install without the licence', async () => {
    const core = new FakeCore();
    const review = await core.uploadPluginPackageFile(NIGHT_OWLS, '/files/dice.zip');
    await expect(core.confirmPluginReview(NIGHT_OWLS, review.reviewId, [], [], false)).rejects.toBeDefined();
  });

  // Fails if a package over the limit isn't refused with the phone's sentence.
  it('refuses a big package', async () => {
    const core = new FakeCore();
    await expect(core.uploadPluginPackageFile(NIGHT_OWLS, `/files/${BIG_PACKAGE}.zip`)).rejects.toMatchObject({
      inner: { message: "This package is over the server's limit of 50 MB." },
    });
  });

  // Fails if a secret's text comes back in a record, or "" overwrites the stored one.
  it("keeps a secret off the record and keeps it when it's sent empty", async () => {
    const core = new FakeCore();
    const saved = await core.setPluginConfig(NIGHT_OWLS, TICKETS, [
      { key: 'title', value: 'Desk', hasValue: true },
      { key: 'token', value: '', hasValue: true },
    ]);
    expect(saved.config.find((value) => value.key === 'token')).toEqual({ key: 'token', value: '', hasValue: true });
    expect(core.plugins.secret(NIGHT_OWLS, TICKETS, 'token')).toBe('sk-live-123');
    await core.setPluginConfig(NIGHT_OWLS, TICKETS, [{ key: 'token', value: 'sk-new', hasValue: true }]);
    expect(core.plugins.secret(NIGHT_OWLS, TICKETS, 'token')).toBe('sk-new');
  });

  // Fails if running, restart or uninstall don't change the plugin the way the core reports.
  it('stops, restarts and uninstalls', async () => {
    const core = new FakeCore();
    expect((await core.setPluginRunning(NIGHT_OWLS, TICKETS, false)).state).toBe(PluginState.Stopped);
    expect((await core.restartPlugin(NIGHT_OWLS, BOARD)).state).toBe(PluginState.Running);
    await core.uninstallPlugin(NIGHT_OWLS, TICKETS, true);
    expect((await core.fetchPlugins(NIGHT_OWLS)).map((plugin) => plugin.id)).toEqual([BOARD]);
    expect(core.plugins.secret(NIGHT_OWLS, TICKETS, 'token')).toBeUndefined();
  });

  // Fails if log lines reach a page that isn't watching, or don't reach one that is.
  it('sends log lines only while watched', async () => {
    const core = new FakeCore();
    core.plugins.writeLog(NIGHT_OWLS, TICKETS, ['before']);
    await core.watchPluginLog(NIGHT_OWLS, TICKETS, true);
    core.plugins.writeLog(NIGHT_OWLS, TICKETS, ['during'], PluginLogLevel.Warn);
    await core.watchPluginLog(NIGHT_OWLS, TICKETS, false);
    core.plugins.writeLog(NIGHT_OWLS, TICKETS, ['after']);
    const appended = (await drain(core)).filter(MobileEvent.PluginLogAppended.instanceOf);
    expect(appended.map((event) => event.inner.lines.map((line) => line.text))).toEqual([['during']]);
    const older = await core.fetchPluginLog(NIGHT_OWLS, TICKETS, 3, 100);
    expect(older.map((line) => line.text)).toEqual(['before', 'during']);
  });
});
