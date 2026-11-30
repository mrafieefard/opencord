// What the user may do to this member, under their profile wherever it opens
// (the members list, a message, a call): hand out and take away roles, kick
// and ban. Nothing shows for someone they may not act on (mayActOn.ts: not
// themselves, not the owner, not someone at or above their own rank).
//
// Kick and ban ask first with the desktop's words and take an optional
// reason, typed above the two buttons and sent with whichever is confirmed.
// A role saves when touched. A refusal is a toast with the server's words.
import { useState } from 'react';
import { StyleSheet, View } from 'react-native';

import { refusalSentence, report } from '@/core';
import { roleRank } from '@/features/admin/roleRules';
import { usePending } from '@/features/admin/usePending';
import { banMember, kickMember, setMemberRole } from '@/state/actions/members';
import { useAppStore } from '@/state/store';
import { Button, confirm, SettingsRow, SettingsSection, space } from '@/ui';

import { actorOf, assignableRoles, mayActOn, mayGrantRole, memberContextOf } from './mayActOn';

export const KICK_BODY = 'They leave the server now and can come back with an invite.';
export const BAN_BODY = 'They leave the server now and cannot come back until someone lifts the ban in server settings.';
export const REASON_MAX = 512;
const NOTHING_HELD: ReadonlySet<string> = new Set();

export function MemberModeration({ serverKey, userId }: { serverKey: string; userId: string }) {
  const snapshot = useAppStore((state) => state.servers[serverKey]?.snapshot);
  const [reason, setReason] = useState('');
  const [editing, setEditing] = useState(false);
  const { shown, touch } = usePending();
  if (!snapshot) return null;
  const member = snapshot.members.find((entry) => entry.user.id === userId);
  if (!member) return null;
  const actor = actorOf(snapshot);
  const may = mayActOn(actor, memberContextOf(snapshot, userId));
  if (!may.kick && !may.ban && !may.roles) return null;
  const name = member.nickname ?? member.user.displayName;
  const roles = may.roles ? assignableRoles(snapshot, actor) : [];
  // What the user holds is only read while the checklist shows (it reads the facade's names).
  const held = editing ? roleRank(snapshot).held : NOTHING_HELD;

  const remove = (kind: 'Kick' | 'Ban') =>
    confirm({
      title: `${kind} ${name}?`,
      message: kind === 'Kick' ? KICK_BODY : BAN_BODY,
      confirmTitle: kind,
      destructive: true,
      onConfirm: () => report(kind === 'Kick' ? kickMember(serverKey, userId, reason) : banMember(serverKey, userId, reason), kind === 'Kick' ? 'kick member' : 'ban member', refusalSentence),
    });

  return (
    <View style={styles.box}>
      {roles.length > 0 && (
        <>
          <Button title={editing ? 'Done' : 'Edit roles'} variant="secondary" icon="people" onPress={() => setEditing((current) => !current)} />
          {editing && (
            <SettingsSection>
              {roles.map((role) => {
                const has = shown(role.id, member.roleIds.includes(role.id));
                // Taking a role away needs only the rank; giving it needs its permissions too.
                const grantable = has || mayGrantRole(role, held);
                return (
                  <SettingsRow
                    key={role.id}
                    kind="check"
                    label={role.name}
                    detail={grantable ? undefined : "You don't have every permission this role carries"}
                    checked={has}
                    onPress={() => {
                      if (!grantable) return;
                      touch(role.id, !has, () => setMemberRole(serverKey, userId, role.id, !has), 'change roles');
                    }}
                  />
                );
              })}
            </SettingsSection>
          )}
        </>
      )}
      {(may.kick || may.ban) && (
        <View style={styles.remove}>
          <SettingsSection>
            <SettingsRow kind="text" label="Reason (optional)" value={reason} maxLength={REASON_MAX} onChange={setReason} />
          </SettingsSection>
          <View style={styles.buttons}>
            {may.kick && <Button title="Kick" variant="danger" onPress={() => remove('Kick')} />}
            {may.ban && <Button title="Ban" variant="danger" onPress={() => remove('Ban')} />}
          </View>
        </View>
      )}
    </View>
  );
}

const styles = StyleSheet.create({
  box: { gap: space.md },
  remove: { gap: space.md },
  buttons: { flexDirection: 'row', gap: space.sm },
});
