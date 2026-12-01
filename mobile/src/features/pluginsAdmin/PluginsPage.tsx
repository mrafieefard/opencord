// Server settings → Plugins (desktop: plugins_page.dart): the installed
// plugins (icon, name, version, state), the reviews waiting on the server,
// and `Choose a file` in the header, which picks a package from Files,
// sends it for review (the facade refuses one over the server's limit
// before reading it), and opens the review.
//
// A review waiting here was left by a review page that never closed (the
// app killed): `Review` opens it, `Retry` throws it away and picks the
// package again.
import type { PluginRecord, PluginReviewRecord } from '@opencord/core-native';
import { router, useNavigation, type Href } from 'expo-router';
import { useCallback, useEffect, useLayoutEffect, useRef, useState } from 'react';
import { ActivityIndicator, StyleSheet, View } from 'react-native';

import { refusalSentence } from '@/core';
import { errorKind } from '@/core/errors';
import { FieldError } from '@/features/admin/RolePage';
import { useLive } from '@/features/admin/useLive';
import { discardReview, loadPlugins, pickPackage, uploadPackage } from '@/state/actions/plugins';
import { useAppStore } from '@/state/store';
import { Button, Icon, IconButton, Row, SettingsList, SettingsSection, space, Text } from '@/ui';

import { stateLabel } from './pluginParts';

export const NO_PLUGINS_YET = 'No plugins yet.';
export const INSPECTING = 'Inspecting plugin package...';

export function pluginsRoute(serverKey: string): Href {
  return `/server/${serverKey}/settings/plugins`;
}

export function pluginRoute(serverKey: string, pluginId: string): Href {
  return `/server/${serverKey}/settings/plugins/${pluginId}`;
}

export function reviewRoute(serverKey: string, reviewId: string): Href {
  return `/server/${serverKey}/settings/plugins/review/${reviewId}`;
}

/** A waiting review's line: the desktop's sentence for a dev push, else its name and version. */
export function reviewLabel(review: PluginReviewRecord): string {
  return review.dev ? `${review.plugin.name} wants to update from dev mode` : `${review.plugin.name} ${review.plugin.version}`;
}

export function PluginsPage({ serverKey }: { serverKey: string }) {
  const navigation = useNavigation();
  const entry = useAppStore((state) => state.pluginsAdmin[serverKey]);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [busy, setBusy] = useState<'picking' | 'inspecting' | null>(null);
  const [uploadError, setUploadError] = useState<string | null>(null);
  const live = useLive();
  // A second press while one pick runs would open two.
  const running = useRef(false);

  const load = useCallback(() => {
    loadPlugins(serverKey).catch((error: unknown) => {
      console.warn(`load plugins failed: ${errorKind(error)}`);
      if (live.current) setLoadError(refusalSentence(error));
    });
  }, [serverKey, live]);

  useEffect(() => {
    load();
  }, [load]);

  const choose = useCallback(
    async (replacing?: string) => {
      if (running.current) return;
      running.current = true;
      setUploadError(null);
      setBusy('picking');
      try {
        const path = await pickPackage();
        if (path === null) return;
        if (replacing !== undefined) await discardReview(serverKey, replacing);
        if (live.current) setBusy('inspecting');
        const result = await uploadPackage(serverKey, path);
        if ('error' in result) {
          if (live.current) setUploadError(result.error);
          return;
        }
        // The page went while the package was inspected: nothing would open the review, so nothing would close it.
        if (!live.current) {
          await discardReview(serverKey, result.review.reviewId);
          return;
        }
        router.push(reviewRoute(serverKey, result.review.reviewId));
      } catch (error: unknown) {
        console.warn(`choose plugin package failed: ${errorKind(error)}`);
        if (live.current) setUploadError(refusalSentence(error));
      } finally {
        running.current = false;
        if (live.current) setBusy(null);
      }
    },
    [serverKey, live],
  );

  useLayoutEffect(() => {
    navigation.setOptions({
      headerRight: () => <IconButton icon="add" label="Choose a file" disabled={busy !== null} onPress={() => void choose()} />,
    });
  }, [navigation, busy, choose]);

  const plugins = entry?.plugins ?? null;
  const reviews = entry?.reviews ?? [];

  return (
    <SettingsList>
      {busy === 'inspecting' && (
        <View style={styles.inspecting}>
          <ActivityIndicator />
          <Text variant="callout" color="textSecondary">
            {INSPECTING}
          </Text>
        </View>
      )}
      {uploadError !== null && <FieldError text={uploadError} />}

      {reviews.length > 0 && (
        <SettingsSection title="Waiting for review">
          {reviews.map((review) => (
            <View key={review.reviewId} style={styles.review}>
              <View style={styles.reviewLine}>
                <Icon name="extension" size={20} color="textSecondary" />
                <Text variant="body" numberOfLines={2} style={styles.text}>
                  {reviewLabel(review)}
                </Text>
              </View>
              <View style={styles.reviewButtons}>
                <Button title="Review" variant="secondary" disabled={busy !== null} onPress={() => router.push(reviewRoute(serverKey, review.reviewId))} />
                <Button title="Retry" variant="plain" disabled={busy !== null} onPress={() => void choose(review.reviewId)} />
              </View>
            </View>
          ))}
        </SettingsSection>
      )}

      {plugins === null ? (
        loadError === null ? (
          <View style={styles.center}>
            <ActivityIndicator />
          </View>
        ) : (
          <View style={styles.center}>
            <FieldError text={loadError} />
            <Button
              title="Retry"
              variant="secondary"
              onPress={() => {
                setLoadError(null);
                load();
              }}
            />
          </View>
        )
      ) : plugins.length === 0 ? (
        <View style={styles.empty}>
          <Text variant="footnote" color="textMuted">
            {NO_PLUGINS_YET}
          </Text>
        </View>
      ) : (
        <SettingsSection title="Installed plugins">
          {plugins.map((plugin) => (
            <PluginRow key={plugin.id} plugin={plugin} onPress={() => router.push(pluginRoute(serverKey, plugin.id))} />
          ))}
        </SettingsSection>
      )}
    </SettingsList>
  );
}

/** A plugin's row: icon, name, version and state. Task 4 makes it open the plugin's page. */
export function PluginRow({ plugin, onPress }: { plugin: PluginRecord; onPress?: () => void }) {
  const status = `${plugin.version} · ${stateLabel(plugin.state)}`;
  return (
    <Row accessibilityLabel={`${plugin.name}, ${status}`} height={64} onPress={onPress} style={styles.row}>
      <View style={styles.icon}>
        <Icon name="extension" size={22} color="textSecondary" />
      </View>
      <View style={styles.text}>
        <Text variant="body" numberOfLines={1}>
          {plugin.name}
        </Text>
        <Text variant="footnote" color="textMuted" numberOfLines={1}>
          {status}
        </Text>
      </View>
    </Row>
  );
}

const styles = StyleSheet.create({
  inspecting: { flexDirection: 'row', alignItems: 'center', gap: space.sm, paddingHorizontal: space.lg, paddingVertical: space.md },
  review: { paddingHorizontal: space.lg, paddingVertical: space.md, gap: space.sm },
  reviewLine: { flexDirection: 'row', alignItems: 'center', gap: space.md },
  reviewButtons: { flexDirection: 'row', gap: space.sm },
  row: { paddingHorizontal: space.lg },
  icon: { width: 28, alignItems: 'center', marginRight: space.md },
  text: { flex: 1 },
  center: { alignItems: 'center', padding: space.xxxl, gap: space.md },
  empty: { paddingHorizontal: space.lg, paddingVertical: space.lg },
});
