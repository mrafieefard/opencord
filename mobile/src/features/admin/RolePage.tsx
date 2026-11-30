// One role (desktop: roles_page.dart's `_RoleEditor`): its name, colour,
// display options, upload limit and permissions, with the desktop's words
// and rules.
//
// - Switches and the colour save on touch (design §6.2), each sending only
//   its own field; a permission is the role's current set with only that
//   name changed (state/actions/roles.ts). What a control shows is the
//   store's live role, with a touch on its way shown until it settles; a
//   refusal is a toast with the server's words, and the control shows the
//   role as it is again.
// - The name and the upload limit are text, saved with the header's Save,
//   which sends only what changed. Until the user edits one it follows the
//   store, so someone else's change shows; once edited it keeps the user's
//   text through anyone else's change to the role.
// - A role the user may not change (a plugin's, one at or above their own)
//   shows its values with no controls, under the desktop's sentence.
// - The role deleted while the page is open (by someone else) closes it
//   with the app's not-found sentence; deleting it here goes back quietly.
import * as Clipboard from 'expo-clipboard';
import { MobileError, permissionNames } from '@opencord/core-native';
import { router } from 'expo-router';
import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react';
import { Platform, StyleSheet, View } from 'react-native';
import { Touchable } from 'react-native-gesture-handler';

import { refusalSentence, report } from '@/core';
import { deleteRole, setRolePermission, updateRoleFields } from '@/state/actions/roles';
import { toast } from '@/state/actions/ui';
import { useAppStore } from '@/state/store';
import { confirm, EmptyState, Icon, onHue, SettingsList, SettingsRow, SettingsSection, space, Text, TOUCH, useSaveButton, useTheme } from '@/ui';

import { PermissionsSentence } from './ChannelOverwritePage';
import { permissionGroups, permissionTitle } from './permissionInfo';
import { roleColorChoices, roleColorHex, roleColorName } from './roleColors';
import { initialLimit, limitBytes, limitDigits, limitError, ownUploadLimit, sameLimit, type LimitDraft, type LimitUnit } from './roleLimit';
import { canChangePermission, canManageRole, roleRank } from './roleRules';
import { useLive } from './useLive';

export const GONE = "That's gone. It may have been deleted.";
export const NAME_REQUIRED = 'The role needs a name.';
export const ADMINISTRATOR_SENTENCE =
  'Administrators have every permission in every channel, whatever the channels say, and can manage everything below their own role. Give it only to people you would trust with the whole server.';
export const HIGHER_ROLE_SENTENCE = 'This role is at or above your own, so you can look but not change it.';
export const NOT_HELD_SENTENCE = "You don't have this permission, so you can't change it";

/** The desktop's sentence for a plugin's role, with the plugin's name as it finds it. */
export function pluginRoleSentence(name: string): string {
  return `Belongs to the plugin ${name}. Its permissions follow the plugin's.`;
}

/** The role name's longest, as the desktop's field takes it. */
const NAME_MAX = 100;
/** Digits the size field takes: more than any limit a server allows, in MB. */
const SIZE_MAX = 7;

const UNITS: { key: LimitUnit; label: string }[] = [
  { key: 'MB', label: 'MB' },
  { key: 'GB', label: 'GB' },
];

/** A touch on its way to the server: its value, and which touch it was. */
interface Pending {
  value: boolean | number;
  touch: number;
}

export function RolePage({ serverKey, roleId }: { serverKey: string; roleId: string }) {
  const live = useLive();
  const snapshot = useAppStore((state) => state.servers[serverKey]?.snapshot);
  const role = snapshot?.roles.find((entry) => entry.id === roleId);

  const [pending, setPending] = useState<ReadonlyMap<string, Pending>>(new Map());
  const touches = useRef(0);
  // The text fields: null until the user edits one, while it follows the store.
  const [nameDraft, setNameDraft] = useState<string | null>(null);
  const [limitDraft, setLimitDraft] = useState<LimitDraft | null>(null);
  const [saving, setSaving] = useState(false);
  // What the fields hold now, for a save that settles after the user typed on.
  const drafts = useRef({ name: nameDraft, limit: limitDraft });
  useLayoutEffect(() => {
    drafts.current = { name: nameDraft, limit: limitDraft };
  }, [limitDraft, nameDraft]);

  // Seen, then gone: deleted by someone else (or by this page, which goes back itself).
  const seen = useRef(false);
  const deleting = useRef(false);
  const closed = useRef(false);
  useEffect(() => {
    if (role) {
      seen.current = true;
      return;
    }
    if (!seen.current || deleting.current || closed.current) return;
    closed.current = true;
    toast(GONE);
    router.back();
  }, [role]);

  const view = useMemo(() => {
    if (!snapshot || !role) return null;
    const rank = roleRank(snapshot);
    const everyone = role.id === snapshot.everyoneRoleId;
    const plugin = role.pluginId !== undefined;
    const pluginName = plugin ? (snapshot.pluginUsers.find((user) => user.pluginId === role.pluginId)?.name ?? role.name) : null;
    return { rank, everyone, plugin, pluginName, editable: canManageRole(rank, role), bounds: ownUploadLimit(snapshot) };
  }, [role, snapshot]);

  const shownLimit = view && role ? (limitDraft ?? initialLimit(role, view.everyone, view.bounds.ceiling)) : null;
  const nameEdited = role !== undefined && nameDraft !== null && nameDraft.trim() !== role.name;
  const limitEdited = role !== undefined && view !== null && limitDraft !== null && !sameLimit(limitDraft, initialLimit(role, view.everyone, view.bounds.ceiling));

  const onSave = useCallback(async () => {
    const current = useAppStore.getState().servers[serverKey]?.snapshot?.roles.find((entry) => entry.id === roleId);
    if (!current || !view) return;
    const { name, limit } = drafts.current;
    const changes: { name?: string; maxUploadBytes?: number } = {};
    if (name !== null) {
      const trimmed = name.trim();
      if (trimmed === '') throw new MobileError.InvalidInput({ message: NAME_REQUIRED });
      if (trimmed !== current.name) changes.name = trimmed;
    }
    if (limit !== null && !sameLimit(limit, initialLimit(current, view.everyone, view.bounds.ceiling))) {
      const problem = limitError(limit, view.everyone, view.bounds);
      if (problem !== null) throw new MobileError.InvalidInput({ message: problem });
      changes.maxUploadBytes = limitBytes(limit) ?? 0;
    }
    setSaving(true);
    try {
      await updateRoleFields(serverKey, roleId, changes);
      // Saved: the fields follow the store again, unless edited since.
      if (drafts.current.name === name) setNameDraft(null);
      if (drafts.current.limit === limit) setLimitDraft(null);
    } finally {
      setSaving(false);
    }
  }, [roleId, serverKey, view]);

  useSaveButton({ dirty: Boolean(view?.editable) && (nameEdited || limitEdited), saving, onSave, describe: refusalSentence });

  const touch = (key: string, value: boolean | number, save: () => Promise<void>) => {
    touches.current += 1;
    const mine = touches.current;
    setPending((current) => new Map(current).set(key, { value, touch: mine }));
    report(
      save().finally(() => {
        // A later touch on the same control keeps its own.
        setPending((current) => {
          if (current.get(key)?.touch !== mine) return current;
          const next = new Map(current);
          next.delete(key);
          return next;
        });
      }),
      'save role',
      refusalSentence,
    );
  };

  if (!snapshot || !role || !view || !shownLimit) return <EmptyState title={GONE} />;
  const { editable, everyone, plugin, pluginName, rank } = view;
  const names = permissionNames(role.permissions);
  const shownFlag = (key: string, value: boolean): boolean => {
    const touched = pending.get(key)?.value;
    return typeof touched === 'boolean' ? touched : value;
  };
  const touchedColor = pending.get('color')?.value;
  const shownColor = typeof touchedColor === 'number' ? touchedColor : role.color;

  const flag = (key: 'hoist' | 'mentionable', value: boolean) =>
    touch(key, value, () => updateRoleFields(serverKey, roleId, { [key]: value }));
  const color = (value: number) => touch('color', value, () => updateRoleFields(serverKey, roleId, { color: value }));
  const permission = (name: string, on: boolean) => touch(`permission:${name}`, on, () => setRolePermission(serverKey, roleId, name, on));

  const copyId = () => report(Clipboard.setStringAsync(role.id).then(() => toast('Role ID copied')), 'copy role id');
  const remove = () =>
    confirm({
      title: `Delete ${role.name}?`,
      message: 'Everyone who has this role loses it.',
      confirmTitle: 'Delete role',
      destructive: true,
      onConfirm: () => {
        deleting.current = true;
        report(
          deleteRole(serverKey, roleId).then(
            () => {
              if (live.current) router.back();
            },
            (error: unknown) => {
              deleting.current = false;
              throw error;
            },
          ),
          'delete role',
          refusalSentence,
        );
      },
    });

  const nameText = nameDraft ?? role.name;
  const nameProblem = nameDraft !== null && nameDraft.trim() === '' ? NAME_REQUIRED : null;
  const limitProblem = editable ? limitError(shownLimit, everyone, view.bounds) : null;
  const editLimit = (change: Partial<LimitDraft>) => setLimitDraft({ ...shownLimit, ...change });
  const sentence = plugin ? pluginRoleSentence(pluginName ?? role.name) : editable ? null : HIGHER_ROLE_SENTENCE;

  return (
    <SettingsList>
      {sentence !== null && <PermissionsSentence text={sentence} />}
      <SettingsSection>
        {editable && !everyone ? (
          <SettingsRow kind="text" label="Role name" value={nameText} maxLength={NAME_MAX} onChange={setNameDraft} />
        ) : (
          <SettingsRow kind="value" label="Role name" value={role.name} />
        )}
      </SettingsSection>
      {nameProblem !== null && <FieldError text={nameProblem} />}

      {!everyone && (
        <SettingsSection title="Colour">
          {editable ? (
            <ColorGrid
              value={shownColor}
              onPick={(value) => {
                if (value !== shownColor) color(value);
              }}
            />
          ) : (
            <SettingsRow kind="value" label="Colour" value={roleColorName(role.color)} />
          )}
        </SettingsSection>
      )}

      {!everyone && (
        <SettingsSection>
          {editable ? (
            <SettingsRow
              kind="switch"
              label="Display separately"
              detail="Its members get their own section in the list"
              value={shownFlag('hoist', role.hoist)}
              onChange={(value) => flag('hoist', value)}
            />
          ) : (
            <SettingsRow kind="value" label="Display separately" value={onOff(role.hoist)} />
          )}
          {editable ? (
            <SettingsRow kind="switch" label="Allow anyone to @mention it" value={shownFlag('mentionable', role.mentionable)} onChange={(value) => flag('mentionable', value)} />
          ) : (
            <SettingsRow kind="value" label="Allow anyone to @mention it" value={onOff(role.mentionable)} />
          )}
        </SettingsSection>
      )}

      <SettingsSection
        title="Maximum file size"
        footer={
          everyone
            ? 'The largest file anyone can send, unless one of their roles allows more.'
            : 'The largest file members with this role can send. Members get the largest limit among their roles.'
        }
      >
        {!editable ? (
          <SettingsRow kind="value" label="Maximum file size" value={shownLimit.notSet ? 'No limit of its own' : `${shownLimit.text} ${shownLimit.unit}`} />
        ) : shownLimit.notSet ? (
          <SettingsRow kind="value" label="Maximum file size" value="No limit of its own" />
        ) : (
          <SettingsRow
            kind="text"
            label="Maximum file size"
            value={shownLimit.text}
            placeholder="Size"
            maxLength={SIZE_MAX}
            onChange={(text) => editLimit({ text: limitDigits(text) })}
          />
        )}
        {editable && !shownLimit.notSet && (
          <SettingsRow kind="choice" label="Unit" value={shownLimit.unit} options={UNITS} onChange={(unit) => editLimit({ unit: unit === 'GB' ? 'GB' : 'MB' })} />
        )}
        {editable && !everyone && <SettingsRow kind="switch" label="Not set" value={shownLimit.notSet} onChange={(notSet) => editLimit({ notSet })} />}
      </SettingsSection>
      {limitProblem !== null && <FieldError text={limitProblem} />}

      <SettingsSection>
        <SettingsRow kind="action" label="Copy role ID" onPress={copyId} />
      </SettingsSection>

      {permissionGroups.map((group) => (
        <SettingsSection key={group.title} title={group.title} footer={group.title === 'Advanced' ? ADMINISTRATOR_SENTENCE : undefined}>
          {group.permissions.map((info) => {
            // A plugin's role shows none: its permissions follow the plugin's.
            const on = !plugin && names.includes(info.name);
            if (!editable) return <SettingsRow key={info.name} kind="value" label={permissionTitle(info)} value={onOff(on)} />;
            const held = canChangePermission(rank, info.name);
            return (
              <SettingsRow
                key={info.name}
                kind="switch"
                label={permissionTitle(info)}
                detail={held ? info.description : `${info.description}\n${NOT_HELD_SENTENCE}`}
                value={shownFlag(`permission:${info.name}`, on)}
                onChange={(value) => permission(info.name, value)}
                disabled={!held}
              />
            );
          })}
        </SettingsSection>
      ))}

      {editable && !everyone && (
        <SettingsSection>
          <SettingsRow kind="destructive" label="Delete role" onPress={remove} />
        </SettingsSection>
      )}
    </SettingsList>
  );
}

/** New on the phone: a read-only switch's value. */
function onOff(value: boolean): string {
  return value ? 'On' : 'Off';
}

export function FieldError({ text }: { text: string }) {
  return (
    <View style={styles.error}>
      <Icon name="warning" size={14} color="recording" />
      <Text variant="footnote" color="recording" accessibilityRole="alert" style={styles.errorText}>
        {text}
      </Text>
    </View>
  );
}

/** The colours to pick from, as round swatches; the chosen one has a check. */
function ColorGrid({ value, onPick }: { value: number; onPick: (value: number) => void }) {
  const { colors } = useTheme();
  return (
    <View style={styles.grid}>
      {roleColorChoices(value).map((choice) => {
        const hex = roleColorHex(choice.value);
        const chosen = choice.value === value;
        return (
          <Touchable key={choice.value} onPress={() => onPick(choice.value)} hitSlop={2} style={styles.swatchTouch}>
            <View
              accessible
              accessibilityRole="radio"
              accessibilityLabel={choice.name}
              accessibilityState={{ selected: chosen }}
              style={[styles.swatch, hex ? { backgroundColor: hex } : { borderColor: colors.textMuted, borderWidth: 2 }]}
            >
              {chosen && (hex ? <Icon name="check" size={16} tint={onHue} /> : <Icon name="check" size={16} color="text" />)}
            </View>
          </Touchable>
        );
      })}
    </View>
  );
}

const SWATCH = 32;

const styles = StyleSheet.create({
  // In line with the sections' titles, as PermissionsSentence.
  error: { flexDirection: 'row', alignItems: 'center', gap: space.xs, paddingHorizontal: Platform.OS === 'ios' ? space.lg * 2 : space.lg, paddingTop: space.sm },
  errorText: { flex: 1 },
  grid: { flexDirection: 'row', flexWrap: 'wrap', paddingHorizontal: space.md, paddingVertical: space.sm },
  swatchTouch: { width: TOUCH, height: TOUCH, alignItems: 'center', justifyContent: 'center' },
  swatch: { width: SWATCH, height: SWATCH, borderRadius: SWATCH / 2, alignItems: 'center', justifyContent: 'center' },
});
