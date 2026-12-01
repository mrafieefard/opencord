// A plugin's log (desktop: the Log tab): mono lines, each with its level as
// a tag, loaded 100 at a time (older ones as the reader scrolls up) and new
// ones as they are written while the page is open. At most 1,000 lines are
// kept (pluginsAdmin.ts); the list follows new lines only while it is
// scrolled to the bottom; `Share` sends the lines shown as text.
//
// Watching the log costs the server traffic, so it is on only while this is
// on screen and the app is in front.
import { PluginLogLevel, type PluginLogLineRecord } from '@opencord/core-native';
import { useCallback, useEffect, useRef, useState } from 'react';
import { AppState, FlatList, Share, StyleSheet, View, type NativeScrollEvent, type NativeSyntheticEvent } from 'react-native';

import { refusalSentence } from '@/core';
import { errorKind } from '@/core/errors';
import { FieldError } from '@/features/admin/RolePage';
import { loadLog, loadOlder, OLDER_LINES, watchLog } from '@/state/actions/pluginLog';
import { logKey } from '@/state/pluginsAdmin';
import { useAppStore } from '@/state/store';
import { Button, SettingsSection, space, Text, type ColorToken } from '@/ui';

export const NO_LOG = 'Nothing logged yet.';
const NEAR = 24;
const NO_LINES: PluginLogLineRecord[] = [];

const TAG: Record<PluginLogLevel, { text: string; color: ColorToken }> = {
  [PluginLogLevel.Info]: { text: 'INFO', color: 'textMuted' },
  [PluginLogLevel.Warn]: { text: 'WARN', color: 'textSecondary' },
  [PluginLogLevel.Error]: { text: 'ERROR', color: 'recording' },
  [PluginLogLevel.Action]: { text: 'ACTION', color: 'accent' },
};

function clock(atMs: number): string {
  const time = new Date(atMs);
  const two = (value: number) => String(value).padStart(2, '0');
  return `${two(time.getHours())}:${two(time.getMinutes())}:${two(time.getSeconds())}`;
}

/** The lines as text, one per line, for Share. */
export function logText(lines: readonly PluginLogLineRecord[]): string {
  return lines.map((line) => `${clock(line.atMs)} ${TAG[line.level].text} ${line.text}`).join('\n');
}

export function PluginLog({ serverKey, pluginId }: { serverKey: string; pluginId: string }) {
  const lines = useAppStore((state) => state.pluginLogs[logKey(serverKey, pluginId)]) ?? NO_LINES;
  const [error, setError] = useState<string | null>(null);
  const list = useRef<FlatList<PluginLogLineRecord>>(null);
  const atBottom = useRef(true);
  const fetching = useRef(false);
  const exhausted = useRef(false);
  const mounted = useRef(true);

  useEffect(() => {
    mounted.current = true;
    let watching = false;
    const start = () => {
      if (watching) return;
      watching = true;
      // Lines written while it wasn't watched come with the fetch; the ones already shown are kept.
      loadLog(serverKey, pluginId).catch((failure: unknown) => {
        console.warn(`load plugin log failed: ${errorKind(failure)}`);
        if (mounted.current) setError(refusalSentence(failure));
      });
      watchLog(serverKey, pluginId, true).catch((failure: unknown) => console.warn(`watch plugin log failed: ${errorKind(failure)}`));
    };
    const stop = () => {
      if (!watching) return;
      watching = false;
      watchLog(serverKey, pluginId, false).catch((failure: unknown) => console.warn(`unwatch plugin log failed: ${errorKind(failure)}`));
    };
    if (AppState.currentState !== 'background') start();
    const subscription = AppState.addEventListener('change', (state) => (state === 'active' ? start() : stop()));
    return () => {
      mounted.current = false;
      subscription.remove();
      stop();
    };
  }, [serverKey, pluginId]);

  const onScroll = useCallback(
    (event: NativeSyntheticEvent<NativeScrollEvent>) => {
      const { contentOffset, layoutMeasurement, contentSize } = event.nativeEvent;
      atBottom.current = contentOffset.y + layoutMeasurement.height >= contentSize.height - NEAR;
      if (contentOffset.y > NEAR || fetching.current || exhausted.current) return;
      fetching.current = true;
      loadOlder(serverKey, pluginId)
        .then((count) => {
          if (count < OLDER_LINES) exhausted.current = true;
        })
        .catch((failure: unknown) => console.warn(`load older plugin log failed: ${errorKind(failure)}`))
        .finally(() => {
          fetching.current = false;
        });
    },
    [serverKey, pluginId],
  );

  return (
    <SettingsSection title="Log">
      {error !== null && <FieldError text={error} />}
      {lines.length === 0 ? (
        <View style={styles.empty}>
          <Text variant="footnote" color="textMuted">
            {NO_LOG}
          </Text>
        </View>
      ) : (
        <>
          <FlatList
            ref={list}
            testID="plugin-log"
            style={styles.list}
            nestedScrollEnabled
            data={lines as PluginLogLineRecord[]}
            keyExtractor={(line) => String(line.seq)}
            onScroll={onScroll}
            scrollEventThrottle={64}
            maintainVisibleContentPosition={{ minIndexForVisible: 0 }}
            onContentSizeChange={() => {
              if (atBottom.current) list.current?.scrollToEnd({ animated: false });
            }}
            renderItem={({ item }) => <LogLine line={item} />}
          />
          <View style={styles.share}>
            <Button title="Share" variant="secondary" onPress={() => void Share.share({ message: logText(lines) })} />
          </View>
        </>
      )}
    </SettingsSection>
  );
}

function LogLine({ line }: { line: PluginLogLineRecord }) {
  const tag = TAG[line.level];
  return (
    <View style={styles.line} accessibilityLabel={`${tag.text} ${line.text}`}>
      <Text variant="mono" color="textMuted" style={styles.small}>
        {clock(line.atMs)}
      </Text>
      <Text variant="mono" color={tag.color} style={styles.small}>
        {tag.text}
      </Text>
      <Text variant="mono" style={[styles.small, styles.text]}>
        {line.text}
      </Text>
    </View>
  );
}

const styles = StyleSheet.create({
  list: { height: 320 },
  line: { flexDirection: 'row', flexWrap: 'wrap', gap: space.sm, paddingHorizontal: space.lg, paddingVertical: 2 },
  small: { fontSize: 12, lineHeight: 17 },
  text: { flexShrink: 1 },
  empty: { paddingHorizontal: space.lg, paddingVertical: space.lg },
  share: { paddingHorizontal: space.lg, paddingVertical: space.md },
});
