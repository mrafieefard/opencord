// The install or update review (desktop: review_dialog.dart), a page in
// the server sheet's stack. It shows what the package is and who signed
// it (the unsigned and GitHub warnings come before Install), the
// permissions to grant, the hosts it may reach, its settings and the
// licence, then Install (or Update) and Cancel.
//
// A review lives on the server until it's confirmed or discarded. Closing
// this page in any way but Install (Cancel, back, swiping the sheet down,
// the page going because access went) discards it, exactly once, as the
// desktop's close does, but only a review this app uploaded (Cancel always
// discards; another admin's is left for them); never once Install has been
// pressed. One left over by a killed app is in the Plugins list with Review
// and Retry. A review
// that goes by itself (expired, or confirmed on another device) closes the
// page without a discard.
import type { PluginReviewRecord } from '@opencord/core-native';
import { router, useNavigation } from 'expo-router';
import { useCallback, useEffect, useLayoutEffect, useRef, useState } from 'react';
import { StyleSheet, View } from 'react-native';

import { refusalSentence } from '@/core';
import { errorKind } from '@/core/errors';
import { FieldError } from '@/features/admin/RolePage';
import { confirmReview, discardReview, ownsReview } from '@/state/actions/plugins';
import { useAppStore } from '@/state/store';
import { Button, EmptyState, Icon, SettingsList, SettingsRow, SettingsSection, space, Text } from '@/ui';

import { DomainList, grantedToSend, initialGrants, PermissionSwitches, signatureLabel, SignatureNotice } from './pluginParts';
import { ConfigFields } from './ConfigFields';
import { configProblem, configToSend, initialConfig, missingRequired, secretIsSet } from './configModel';

export const REVIEW_GONE = 'This review has ended.';

/** The page's title, the desktop dialog's. */
export function reviewTitle(review: PluginReviewRecord): string {
  return review.installed ? `Update ${review.plugin.name}` : `Install ${review.plugin.name}`;
}

/** Where the review is: still open, Install pressed, or settled (discarded, installed, or gone by itself). */
type Phase = 'open' | 'confirming' | 'done';

export function ReviewSheet({ serverKey, reviewId }: { serverKey: string; reviewId: string }) {
  const review = useAppStore((state) => state.pluginsAdmin[serverKey]?.reviews.find((entry) => entry.reviewId === reviewId));
  // The review as first seen: the page keeps drawing it while it closes.
  const [held] = useState(review);
  const shown = review ?? held;
  if (!shown) return <EmptyState title={REVIEW_GONE} />;
  return <ReviewBody serverKey={serverKey} review={shown} present={review !== undefined} />;
}

function ReviewBody({ serverKey, review, present }: { serverKey: string; review: PluginReviewRecord; present: boolean }) {
  const navigation = useNavigation();
  const plugin = review.plugin;
  const isUpdate = review.installed !== undefined;
  const [grants, setGrants] = useState(() => initialGrants(plugin.permissions));
  // An update's package carries no values: the installed version's are what stays unless changed.
  const stored = review.installed ?? plugin;
  const [initial] = useState(() => initialConfig({ configFields: plugin.configFields, config: stored.config }));
  const [config, setConfig] = useState(initial);
  const [accepted, setAccepted] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const phase = useRef<Phase>('open');
  const mounted = useRef(true);

  useLayoutEffect(() => {
    navigation.setOptions({ title: reviewTitle(review) });
  }, [navigation, review]);

  // [asked] is the person pressing Cancel; any other way out only discards a review this app uploaded,
  // since another admin's (or a dev push) isn't this app's to throw away.
  const discard = useCallback(
    (asked = false) => {
      if (phase.current !== 'open') return;
      phase.current = 'done';
      if (asked || ownsReview(serverKey, review.reviewId)) void discardReview(serverKey, review.reviewId);
    },
    [serverKey, review.reviewId],
  );

  // Gone by itself (expired, installed elsewhere): close, nothing to discard.
  useEffect(() => {
    if (present || phase.current !== 'open') return;
    phase.current = 'done';
    router.back();
  }, [present]);

  // The page going any other way than Install discards the review.
  useEffect(() => {
    mounted.current = true;
    return () => {
      mounted.current = false;
      discard();
    };
  }, [discard]);

  const cancel = () => {
    discard(true);
    router.back();
  };

  const needs = missingRequired(plugin.configFields, config, (key) => secretIsSet(stored, key));
  const canSubmit = !busy && (!review.licenseNeedsAcceptance || accepted) && needs === null;

  const install = () => {
    if (!canSubmit || phase.current !== 'open') return;
    const problem = configProblem(plugin.configFields, config);
    if (problem !== null) {
      setError(problem);
      return;
    }
    // Before anything waits: a back press from here on must not discard it.
    phase.current = 'confirming';
    setBusy(true);
    setError(null);
    confirmReview(serverKey, review.reviewId, grantedToSend(plugin.permissions, grants), configToSend(plugin.configFields, initial, config, review.installed === undefined), accepted).then(
      () => {
        phase.current = 'done';
        if (mounted.current) router.back();
      },
      (failure: unknown) => {
        console.warn(`confirm plugin review failed: ${errorKind(failure)}`);
        phase.current = 'open';
        if (!mounted.current) {
          // The page went while Install was on its way and it failed: nothing would close the review.
          discard();
          return;
        }
        setBusy(false);
        setError(refusalSentence(failure));
      },
    );
  };

  const byLine = `by ${plugin.author}${plugin.license !== '' ? ` · ${plugin.license}` : ''}`;
  const installed = review.installed;

  return (
    <SettingsList>
      <View style={styles.head}>
        <View style={styles.icon}>
          <Icon name="extension" size={26} color="textSecondary" />
        </View>
        <View style={styles.headText}>
          <Text variant="headline" numberOfLines={1}>
            {plugin.name}
          </Text>
          <Text variant="footnote" color="textMuted" numberOfLines={1}>
            {`v${plugin.version} · ${signatureLabel(plugin)}`}
          </Text>
          <Text variant="footnote" color="textSecondary" numberOfLines={2}>
            {byLine}
          </Text>
        </View>
      </View>
      {plugin.description !== '' && (
        <Text variant="callout" color="textSecondary" style={styles.pad}>
          {plugin.description}
        </Text>
      )}
      {installed && (
        <Text variant="callout" color="textSecondary" style={styles.pad}>
          {`This replaces ${installed.name} ${installed.version} by ${installed.author}`}
        </Text>
      )}
      <SignatureNotice plugin={plugin} />

      <PermissionSwitches
        permissions={plugin.permissions}
        grants={grants}
        newPermissions={isUpdate ? review.newPermissions : []}
        disabled={busy}
        onChange={(name, on) => setGrants((current) => ({ ...current, [name]: on }))}
      />
      <DomainList domains={plugin.domains} />
      <ConfigFields
        title="Configuration"
        serverKey={serverKey}
        fields={plugin.configFields}
        values={config}
        disabled={busy}
        secretIsSet={(key) => secretIsSet(stored, key)}
        onChange={(key, value) => setConfig((current) => ({ ...current, [key]: value }))}
      />
      {review.licenseNeedsAcceptance && (
        <SettingsSection>
          <SettingsRow kind="switch" label="I accept the licence" value={accepted} disabled={busy} onChange={setAccepted} />
        </SettingsSection>
      )}

      {needs !== null && <FieldError text={`${needs.label} is required`} />}
      {error !== null && <FieldError text={error} />}
      <View style={styles.buttons}>
        <Button title="Cancel" variant="secondary" disabled={busy} onPress={cancel} />
        <Button title={isUpdate ? 'Update' : 'Install'} variant="primary" loading={busy} disabled={!canSubmit} onPress={install} />
      </View>
    </SettingsList>
  );
}

const styles = StyleSheet.create({
  head: { flexDirection: 'row', alignItems: 'center', gap: space.md, paddingHorizontal: space.lg, paddingTop: space.lg },
  icon: { width: 44, height: 44, alignItems: 'center', justifyContent: 'center' },
  headText: { flex: 1 },
  pad: { paddingHorizontal: space.lg },
  buttons: { flexDirection: 'row', gap: space.sm, padding: space.lg },
});
