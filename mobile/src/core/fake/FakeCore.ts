// A core with no Rust behind it, for tests and for screenshots
// (EXPO_PUBLIC_FAKE_CORE=1). It answers as the core does: the same errors
// with the same words, the echo of a send with its nonce, the events the
// core sends after each call (plan rule 11).
import {
  ActivityEndReason,
  type BanRecord,
  type ChannelChangesRecord,
  type ChannelKind,
  type ChannelPositionRecord,
  type ChannelRecord,
  type CommandListRecord,
  type CommandSettingsChangesRecord,
  type OverwriteRecord,
  type OverwriteTarget,
  type PermissionSet,
  type RoleChangesRecord,
  type RoleRecord,
  type ServerChangesRecord,
  type SoundDraftRecord,
  type SoundSelectionRecord,
  type SoundboardSoundChangesRecord,
  type SoundboardSoundRecord,
  type CameraStartedRecord,
  type ScreenShareRequestRecord,
  type ScreenShareStartedRecord,
  type VideoSupportRecord,
  VideoTrackKindRecord,
  type VideoWantRecord,
  type VoiceSettingsChangesRecord,
  AddServerResult,
  AttachmentKind,
  AttachmentVariant,
  CommandRunStateRecord,
  ConnectionRecord,
  FailureKind,
  MobileError,
  MobileEvent,
  MusicAction,
  MusicPlacement,
  MusicPlayState,
  NoiseSuppression,
  PlaybackItemRecord,
  PresenceStatus,
  UploadPhaseRecord,
  VoiceCueKind,
  VoiceLinkState,
  ConversationStatus,
  FriendStatus,
  OwnDeviceState,
  PrivateEventRecord,
  PrivateMessageKind,
  PrivateSendState,
  PrivateVerification,
  type ActivitySessionRecord,
  type CommandChoiceRecord,
  type CommandOptionValueRecord,
  type CommandOutcomeRecord,
  type DefaultSoundRecord,
  type VoiceDraftRecord,
  type ExternalSoundRecord,
  type IdentityInfo,
  type InviteRecord,
  type KeyWordsRecord,
  type MessageRecord,
  type MusicQueueItemRecord,
  type MusicRepeat,
  type MusicSearchResultsRecord,
  type MusicSessionRecord,
  type MusicSettingsRecord,
  type NewIdentity,
  type OutgoingFileRecord,
  type OwnAvatarRecord,
  type OwnDevicesRecord,
  type PhoneAudioSettings,
  type PrivacySettingsRecord,
  type PrivateContactRecord,
  type PrivateMessageRecord,
  type PrivateOpenedRecord,
  type ServerEntry,
  type SharedServerRecord,
  type UserRecord,
  type ViewOutputRecord,
  type ServerSnapshot,
  type VoiceStateRecord,
  type MusicBlockRecord,
  type PluginConfigValueRecord,
  type PluginLogLineRecord,
  type PluginRecord,
  type PluginReviewRecord,
} from '@opencord/core-native';

import type { CoreApi, PresenceStatusInput } from '../api';
import {
  createFakeContacts,
  createFakeOwnDevices,
  createFakePrivacySettings,
  createFakePrivateMessages,
  createFakeSharedServers,
  KAI_PEER,
  MIRA_PEER,
  wordsForSeed,
} from './privateWorld';
import { FakePlugins } from './pluginsFake';
import { FakeAdmin } from './adminFake';
import {
  CHANNELS,
  NIGHT_OWLS,
  RUST_CLUB,
  SELF_ID,
  WEEKEND_RAID,
  catalogue,
  defaultSounds,
  entries,
  history,
  item,
  members,
  musicSettings,
  session,
  snapshot,
  track,
  user,
} from './world';
import ticketsOpened from './fixtures/tickets-1.json';
import ticketsNew from './fixtures/tickets-2.json';
import ticketsTyped from './fixtures/tickets-3.json';
import ticketsCancelled from './fixtures/tickets-4.json';

interface RecordedStep {
  input: Record<string, unknown> | null;
  batches: unknown[];
}

/** A real tickets session, recorded from the core (plugins M4 Task 6). */
const ticketsSession: RecordedStep[] = [ticketsOpened, ticketsNew, ticketsTyped, ticketsCancelled];

/** What the fake answers for a plugin's asset or image. */
const FAKE_PLUGIN_IMAGE = '/fake/cache/plugin-image.png';

function toPresenceStatus(status: PresenceStatusInput): PresenceStatus {
  if (typeof status === 'string') {
    switch (status) {
      case 'Online':
        return PresenceStatus.Online;
      case 'Idle':
        return PresenceStatus.Idle;
      case 'Dnd':
        return PresenceStatus.Dnd;
      case 'Offline':
        return PresenceStatus.Offline;
    }
  }
  return status;
}

function fakeHash(text: string): string {
  let h = 0;
  for (let i = 0; i < text.length; i++) {
    h = ((h << 5) - h + text.charCodeAt(i)) | 0;
  }
  return 'fake-avatar-' + Math.abs(h).toString(16).padStart(8, '0');
}

export type Scenario = 'default' | 'empty';

export interface FakeOptions {
  now?: () => number;
  scenario?: Scenario;
  /** A file for an attachment; tests leave the default path. */
  files?: (attachmentId: string, variant: AttachmentVariant) => Promise<string>;
  /** Time between an upload's steps. */
  uploadStepMs?: number;
  /** Speaking that changes by itself, for the running app. */
  live?: boolean;
  /** Time between a call's connection stats; none unless set, or `live` (1000). */
  statsMs?: number;
  /** This person's other devices; the fake world's one offering device by default. */
  ownDevices?: OwnDevicesRecord;
}

/** How long a device approved here takes to show up with this device's key. */
const APPROVED_LISTED_MS = 1_000;

interface Waiter {
  generation: bigint;
  max: number;
  resolve: (events: MobileEvent[]) => void;
}

interface Upload {
  serverKey: string;
  cancelled: boolean;
}

const SECRET_LEN = 32;
const PRIVATE_KEY_LEN = 32;
const MESSAGE_MAX_CHARS = 4000;
const NAME_MAX_CHARS = 32;
const BACKUP_PREFIX = 'opencord-identity-v1';

function invalid(message: string): never {
  throw new MobileError.InvalidInput({ message });
}

function hex(bytes: Uint8Array): string {
  return Array.from(bytes, (byte) => byte.toString(16).padStart(2, '0')).join('');
}

/** The core's single-line name rule: trimmed, 1–32 characters, no controls. */
function checkName(name: string): string {
  const trimmed = name.trim();
  if (trimmed.length === 0) invalid('display name must not be empty');
  if (/[\u0000-\u001f\u007f-\u009f]/.test(trimmed)) invalid('display name must not contain control characters');
  if ([...trimmed].length > NAME_MAX_CHARS) invalid(`display name must be at most ${NAME_MAX_CHARS} characters`);
  return trimmed;
}

function checkSecret(secret: ArrayBuffer): Uint8Array {
  if (secret.byteLength !== SECRET_LEN) invalid('an identity secret is exactly 32 bytes');
  return new Uint8Array(secret);
}

function compareIds(a: string, b: string): number {
  const left = BigInt(a);
  const right = BigInt(b);
  return left < right ? -1 : left > right ? 1 : 0;
}

export class FakeCore implements CoreApi {
  readonly calls: { method: keyof CoreApi; args: unknown[] }[] = [];
  readonly scenario: Scenario;
  private readonly now: () => number;
  private readonly files: FakeOptions['files'];
  private readonly uploadStepMs: number;
  private queue: MobileEvent[] = [];
  private generation = 0n;
  private viewGeneration = 0n;
  private viewQueue: ViewOutputRecord[] = [];
  private viewWaiter: ((records: ViewOutputRecord[]) => void) | null = null;
  private viewOpenGate: Promise<void> | null = null;
  private viewIds = 0;
  private openViews = new Set<string>();
  private activities: ActivitySessionRecord[] = [];
  private waiter: Waiter | null = null;
  private failures = new Map<keyof CoreApi, unknown>();
  private settings = new Map<string, string>();
  private servers: ServerEntry[];
  private trusted = new Set<string>();
  private invites = new Map<string, InviteRecord[]>();
  private messages = new Map<string, MessageRecord[]>();
  private sessions = new Map<string, MusicSessionRecord>();
  private uploads = new Map<string, Upload>();
  private voice: VoiceStateRecord | null = null;
  private voiceServer: string | null = null;
  private readonly statsMs: number;
  private statsTimer: ReturnType<typeof setInterval> | null = null;
  /** Other people's voice states, as moderation changes them; read from the world first. */
  private others = new Map<string, Map<string, VoiceStateRecord>>();
  private musicBlocked = new Map<string, MusicBlockRecord[]>();
  private nextId = 900_000;
  private name = 'Ava';
  private loaded = false;
  /** The key the private database is sealed with, in hex; null until made. */
  private privateSealedWith: string | null = null;
  private privateOpened = false;
  readonly privateContactsMap = new Map<string, PrivateContactRecord>();
  readonly privateMessagesMap = new Map<string, PrivateMessageRecord[]>();
  private privateOwnDevicesData: OwnDevicesRecord = createFakeOwnDevices();
  private privatePrivacySettingsData: PrivacySettingsRecord = createFakePrivacySettings();
  private privateSharedServersData: SharedServerRecord[] = createFakeSharedServers();
  private readonly live: boolean;
  /** The server-running calls (phone P4); its open trim drafts are `admin.openDrafts`. */
  /** The plugin-management calls (phone P6). */
  readonly plugins = new FakePlugins(
    (...events) => this.emit(...events),
    () => this.id(),
    () => this.now(),
  );
  readonly admin = new FakeAdmin(
    (...events) => this.emit(...events),
    () => this.id(),
    () => this.now(),
  );

  constructor(options: FakeOptions = {}) {
    this.live = options.live ?? false;
    this.statsMs = options.statsMs ?? (options.live ? 1000 : 0);
    this.now = options.now ?? Date.now;
    this.scenario = options.scenario ?? 'default';
    this.files = options.files;
    this.uploadStepMs = options.uploadStepMs ?? 400;
    if (options.ownDevices) this.privateOwnDevicesData = options.ownDevices;
    this.servers = this.scenario === 'empty' ? [] : entries();
    if (this.scenario !== 'empty') {
      const now = this.now();
      this.privateOpened = true;
      this.privateContactsMap = createFakeContacts(now);
      this.privateMessagesMap = createFakePrivateMessages(now);
    }
    if (this.scenario === 'default') {
      const now = this.now();
      this.messages.set(this.key(NIGHT_OWLS, CHANNELS.general), history(CHANNELS.general, 120, now, 100_000));
      this.messages.set(this.key(NIGHT_OWLS, CHANNELS.musicRequests), history(CHANNELS.musicRequests, 8, now - 3_600_000, 200_000));
      this.messages.set(this.key(NIGHT_OWLS, CHANNELS.offTopic), []);
      this.sessions.set(this.key(NIGHT_OWLS, CHANNELS.lounge), session(CHANNELS.lounge, now));
    }
    if (options.live) setInterval(() => this.toggleSpeaking(), 2000);
  }

  // Test hooks ---------------------------------------------------------

  /** Delivers events as the core would, in order. */
  emit(...events: MobileEvent[]): void {
    this.queue.push(...events);
    this.flush();
  }

  /** The next call of `method` fails with `error`. */
  failNext(method: keyof CoreApi, error: unknown): void {
    this.failures.set(method, error);
  }

  /** This person's other devices change, as a server's listing changes them. */
  setOwnDevices(own: OwnDevicesRecord): void {
    this.privateOwnDevicesData = own;
    this.emitOwnDevices();
  }

  /** The identity a fake start uses (design: deep links open at once). */
  fakeIdentity(): { secret: ArrayBuffer; name: string } {
    return { secret: new Uint8Array(SECRET_LEN).fill(7).buffer, name: 'Ava' };
  }

  // Events -------------------------------------------------------------

  eventsAttach(): bigint {
    this.enter('eventsAttach', []);
    this.generation += 1n;
    if (this.waiter) {
      const waiter = this.waiter;
      this.waiter = null;
      waiter.resolve([]);
    }
    return this.generation;
  }

  nextEvents(generation: bigint, max: number): Promise<MobileEvent[]> {
    this.enter('nextEvents', [generation, max]);
    if (generation !== this.generation) return Promise.resolve([]);
    if (this.queue.length > 0) return Promise.resolve(this.queue.splice(0, max));
    return new Promise((resolve) => {
      this.waiter = { generation, max, resolve };
    });
  }

  private flush(): void {
    if (!this.waiter || this.queue.length === 0) return;
    const waiter = this.waiter;
    this.waiter = null;
    waiter.resolve(this.queue.splice(0, waiter.max));
  }

  // Setup and identity -------------------------------------------------

  coreInit(dataDir: string, cacheDir: string): void {
    this.enter('coreInit', [dataDir, cacheDir]);
  }

  coreVersion(): string {
    return '0.0.1-fake';
  }

  settingsGet(key: string): string | undefined {
    this.enter('settingsGet', [key]);
    return this.settings.get(key);
  }

  settingsSet(key: string, value: string | undefined): void {
    this.enter('settingsSet', [key, value]);
    if (value === undefined) this.settings.delete(key);
    else this.settings.set(key, value);
  }

  identityGenerate(): NewIdentity {
    this.enter('identityGenerate', []);
    const secret = new Uint8Array(SECRET_LEN);
    for (let index = 0; index < SECRET_LEN; index += 1) secret[index] = Math.floor(Math.random() * 256);
    return { secret: secret.buffer, info: this.info(secret) };
  }

  identityCheck(secret: ArrayBuffer, displayName: string): IdentityInfo {
    this.enter('identityCheck', [secret, displayName]);
    const bytes = checkSecret(secret);
    checkName(displayName);
    return this.info(bytes);
  }

  identityLoad(secret: ArrayBuffer, displayName: string): IdentityInfo {
    this.enter('identityLoad', [secret, displayName]);
    const bytes = checkSecret(secret);
    this.name = checkName(displayName);
    if (!this.loaded) {
      this.loaded = true;
      for (const server of this.servers) this.connect(server.key);
    }
    return this.info(bytes);
  }

  identityBackupEncode(secret: ArrayBuffer): string {
    this.enter('identityBackupEncode', [secret]);
    const bytes = checkSecret(secret);
    return `${BACKUP_PREFIX}:${hex(bytes)}:00000000`;
  }

  identityBackupDecode(text: string): ArrayBuffer {
    this.enter('identityBackupDecode', [text]);
    const rest = text.trim().startsWith(`${BACKUP_PREFIX}:`) ? text.trim().slice(BACKUP_PREFIX.length + 1) : null;
    if (rest === null) invalid('this is not an Opencord identity backup');
    const secretHex = rest.split(':')[0] ?? '';
    if (!/^[0-9a-f]{64}$/.test(secretHex)) invalid('the identity backup is damaged');
    const bytes = new Uint8Array(SECRET_LEN);
    for (let index = 0; index < SECRET_LEN; index += 1) bytes[index] = parseInt(secretHex.slice(index * 2, index * 2 + 2), 16);
    return bytes.buffer;
  }

  // Private messages ---------------------------------------------------

  /** A private database an earlier install left, sealed with `key`. */
  sealPrivateDatabase(key: ArrayBuffer): void {
    this.privateSealedWith = hex(new Uint8Array(key));
  }

  privateKeyGenerate(): ArrayBuffer {
    this.enter('privateKeyGenerate', []);
    const key = new Uint8Array(PRIVATE_KEY_LEN);
    for (let index = 0; index < PRIVATE_KEY_LEN; index += 1) key[index] = Math.floor(Math.random() * 256);
    return key.buffer;
  }

  /** As the core: a database it can't read with `key` is moved aside and
   * starts fresh; opening again in the same process does nothing. */
  async privateOpen(key: ArrayBuffer): Promise<PrivateOpenedRecord> {
    this.enter('privateOpen', [key]);
    if (key.byteLength !== PRIVATE_KEY_LEN) invalid(`the private key must be 32 bytes, not ${key.byteLength}`);
    if (!this.loaded) throw new MobileError.NoIdentity();
    if (this.privateOpened) return { startedFresh: false, keysReset: false };
    const sealed = hex(new Uint8Array(key));
    const startedFresh = this.privateSealedWith !== null && this.privateSealedWith !== sealed;
    this.privateSealedWith = sealed;
    this.privateOpened = true;
    return { startedFresh, keysReset: false };
  }

  async privateContacts(): Promise<PrivateContactRecord[]> {
    this.enter('privateContacts', []);
    if (!this.privateOpened) throw new MobileError.NotInitialized();
    return Array.from(this.privateContactsMap.values());
  }

  async privateMessages(peer: string, before?: string, limit = 50): Promise<PrivateMessageRecord[]> {
    this.enter('privateMessages', [peer, before, limit]);
    const all = this.privateMessagesMap.get(peer) ?? [];
    let list = all;
    if (before !== undefined) {
      const idx = all.findIndex((m) => m.id === before);
      if (idx !== -1) {
        list = all.slice(idx + 1);
      }
    }
    return list.slice(0, Math.min(Math.max(limit, 1), 100));
  }

  async privateSend(peer: string, content: string): Promise<PrivateMessageRecord> {
    this.enter('privateSend', [peer, content]);
    const id = (this.nextId++).toString(16).padStart(16, '0');
    const sentAtMs = this.now();
    const message: PrivateMessageRecord = {
      id,
      peer,
      outgoing: true,
      kind: PrivateMessageKind.Text,
      content,
      sentAtMs,
      state: PrivateSendState.Sending,
    };
    const list = this.privateMessagesMap.get(peer) ?? [];
    list.unshift(message);
    this.privateMessagesMap.set(peer, list);

    const contact = this.privateContactsMap.get(peer);
    if (contact) {
      const updatedContact = {
        ...contact,
        lastActivityMs: sentAtMs,
        preview: (content.split('\n')[0] ?? '').slice(0, 100),
        conversation: ConversationStatus.Accepted,
        hidden: false,
      };
      this.privateContactsMap.set(peer, updatedContact);
      this.emit(MobileEvent.Private.new({ event: PrivateEventRecord.ContactChanged.new({ contact: updatedContact }) }));
    }

    this.emit(MobileEvent.Private.new({ event: PrivateEventRecord.MessageAdded.new({ message }) }));

    setTimeout(() => {
      const sentMessage = { ...message, state: PrivateSendState.Sent };
      const currentList = this.privateMessagesMap.get(peer) ?? [];
      const idx = currentList.findIndex((m) => m.id === id);
      if (idx !== -1) currentList[idx] = sentMessage;
      this.emit(MobileEvent.Private.new({ event: PrivateEventRecord.MessageChanged.new({ message: sentMessage }) }));
    }, 400);

    if (peer === KAI_PEER) {
      setTimeout(() => {
        this.emit(MobileEvent.Private.new({ event: PrivateEventRecord.Typing.new({ peer }) }));
      }, 2000);
      setTimeout(() => {
        const replyId = (this.nextId++).toString(16).padStart(16, '0');
        const replySentAt = this.now();
        const replyContent = 'sounds good!';
        const replyMessage: PrivateMessageRecord = {
          id: replyId,
          peer: KAI_PEER,
          outgoing: false,
          kind: PrivateMessageKind.Text,
          content: replyContent,
          sentAtMs: replySentAt,
          state: PrivateSendState.Received,
        };
        const currentList = this.privateMessagesMap.get(KAI_PEER) ?? [];
        currentList.unshift(replyMessage);
        this.privateMessagesMap.set(KAI_PEER, currentList);

        this.emit(MobileEvent.Private.new({ event: PrivateEventRecord.MessageAdded.new({ message: replyMessage }) }));

        const c = this.privateContactsMap.get(KAI_PEER);
        if (c) {
          const updatedContact = {
            ...c,
            lastActivityMs: replySentAt,
            preview: replyContent,
            unread: (c.unread ?? 0) + 1,
            hidden: false,
          };
          this.privateContactsMap.set(KAI_PEER, updatedContact);
          this.emit(MobileEvent.Private.new({ event: PrivateEventRecord.ContactChanged.new({ contact: updatedContact }) }));
        }
      }, 3500);
    }

    return message;
  }

  async privateEdit(peer: string, messageId: string, content: string): Promise<void> {
    this.enter('privateEdit', [peer, messageId, content]);
    const list = this.privateMessagesMap.get(peer) ?? [];
    const idx = list.findIndex((m) => m.id === messageId);
    const item = list[idx];
    if (idx !== -1 && item) {
      const edited = { ...item, content, editedAtMs: this.now() };
      list[idx] = edited;
      this.emit(MobileEvent.Private.new({ event: PrivateEventRecord.MessageChanged.new({ message: edited }) }));
    }
  }

  async privateDelete(peer: string, messageId: string): Promise<void> {
    this.enter('privateDelete', [peer, messageId]);
    const list = this.privateMessagesMap.get(peer) ?? [];
    this.privateMessagesMap.set(peer, list.filter((m) => m.id !== messageId));
    this.emit(MobileEvent.Private.new({ event: PrivateEventRecord.MessageDeleted.new({ peer, messageId }) }));
  }

  async privateRetry(messageId: string): Promise<void> {
    this.enter('privateRetry', [messageId]);
    for (const [peer, list] of this.privateMessagesMap.entries()) {
      const idx = list.findIndex((m) => m.id === messageId);
      const item = list[idx];
      if (idx !== -1 && item) {
        const retrying = { ...item, state: PrivateSendState.Sending };
        list[idx] = retrying;
        this.emit(MobileEvent.Private.new({ event: PrivateEventRecord.MessageChanged.new({ message: retrying }) }));
        setTimeout(() => {
          const sent = { ...retrying, state: PrivateSendState.Sent };
          const cur = this.privateMessagesMap.get(peer) ?? [];
          const curIdx = cur.findIndex((m) => m.id === messageId);
          if (curIdx !== -1) cur[curIdx] = sent;
          this.emit(MobileEvent.Private.new({ event: PrivateEventRecord.MessageChanged.new({ message: sent }) }));
        }, 400);
        return;
      }
    }
  }

  async friendRequestSend(serverKey: string, userId: string): Promise<void> {
    this.enter('friendRequestSend', [serverKey, userId]);
    const u = user(userId);
    const peer = u.publicKeyHex;
    const existing = this.privateContactsMap.get(peer) ?? {
      peer,
      name: u.displayName,
      friend: FriendStatus.None,
      requestSpam: false,
      blocked: false,
      conversation: ConversationStatus.None,
      unread: 0,
      muted: false,
      hidden: false,
      newKeys: false,
      verification: PrivateVerification.Unverified,
      reachable: false,
    };
    const updated = { ...existing, friend: FriendStatus.Outgoing };
    this.privateContactsMap.set(peer, updated);
    this.emit(MobileEvent.Private.new({ event: PrivateEventRecord.ContactChanged.new({ contact: updated }) }));
  }

  async friendRequestAnswer(peer: string, accept: boolean): Promise<void> {
    this.enter('friendRequestAnswer', [peer, accept]);
    const contact = this.privateContactsMap.get(peer);
    if (contact) {
      const updated = { ...contact, friend: accept ? FriendStatus.Friends : FriendStatus.None };
      this.privateContactsMap.set(peer, updated);
      this.emit(MobileEvent.Private.new({ event: PrivateEventRecord.ContactChanged.new({ contact: updated }) }));
    }
  }

  async friendRequestCancel(peer: string): Promise<void> {
    this.enter('friendRequestCancel', [peer]);
    const contact = this.privateContactsMap.get(peer);
    if (contact) {
      const updated = { ...contact, friend: FriendStatus.None };
      this.privateContactsMap.set(peer, updated);
      this.emit(MobileEvent.Private.new({ event: PrivateEventRecord.ContactChanged.new({ contact: updated }) }));
    }
  }

  async friendRemove(peer: string): Promise<void> {
    this.enter('friendRemove', [peer]);
    const contact = this.privateContactsMap.get(peer);
    if (contact) {
      const updated = { ...contact, friend: FriendStatus.None };
      this.privateContactsMap.set(peer, updated);
      this.emit(MobileEvent.Private.new({ event: PrivateEventRecord.ContactChanged.new({ contact: updated }) }));
    }
  }

  async messageRequestAccept(peer: string): Promise<void> {
    this.enter('messageRequestAccept', [peer]);
    const contact = this.privateContactsMap.get(peer);
    if (contact) {
      const updated = { ...contact, conversation: ConversationStatus.Accepted };
      this.privateContactsMap.set(peer, updated);
      this.emit(MobileEvent.Private.new({ event: PrivateEventRecord.ContactChanged.new({ contact: updated }) }));
    }
  }

  async messageRequestIgnore(peer: string): Promise<void> {
    this.enter('messageRequestIgnore', [peer]);
    const contact = this.privateContactsMap.get(peer);
    if (contact) {
      const updated = { ...contact, conversation: ConversationStatus.None };
      this.privateContactsMap.set(peer, updated);
      this.emit(MobileEvent.Private.new({ event: PrivateEventRecord.ContactChanged.new({ contact: updated }) }));
    }
  }

  async privateBlock(peer: string): Promise<void> {
    this.enter('privateBlock', [peer]);
    const contact = this.privateContactsMap.get(peer);
    if (contact) {
      const updated = { ...contact, blocked: true, friend: FriendStatus.None };
      this.privateContactsMap.set(peer, updated);
      this.emit(MobileEvent.Private.new({ event: PrivateEventRecord.ContactChanged.new({ contact: updated }) }));
    }
  }

  async privateUnblock(peer: string): Promise<void> {
    this.enter('privateUnblock', [peer]);
    const contact = this.privateContactsMap.get(peer);
    if (contact) {
      const updated = { ...contact, blocked: false };
      this.privateContactsMap.set(peer, updated);
      this.emit(MobileEvent.Private.new({ event: PrivateEventRecord.ContactChanged.new({ contact: updated }) }));
    }
  }

  async privacySettings(): Promise<PrivacySettingsRecord> {
    this.enter('privacySettings', []);
    return { ...this.privatePrivacySettingsData };
  }

  async privacySettingsSet(settings: PrivacySettingsRecord): Promise<void> {
    this.enter('privacySettingsSet', [settings]);
    this.privatePrivacySettingsData = { ...settings };
  }

  async privateOpenConversation(serverKey: string, userId: string): Promise<PrivateContactRecord> {
    this.enter('privateOpenConversation', [serverKey, userId]);
    const u = user(userId);
    const peer = u.publicKeyHex;
    let contact = this.privateContactsMap.get(peer);
    if (!contact) {
      contact = {
        peer,
        name: u.displayName,
        friend: FriendStatus.None,
        requestSpam: false,
        blocked: false,
        conversation: ConversationStatus.Accepted,
        relayServerKey: serverKey,
        unread: 0,
        muted: false,
        hidden: false,
        newKeys: false,
        verification: PrivateVerification.Unverified,
        reachable: true,
      };
    } else {
      contact = { ...contact, conversation: ConversationStatus.Accepted, hidden: false, relayServerKey: serverKey };
    }
    this.privateContactsMap.set(peer, contact);
    this.emit(MobileEvent.Private.new({ event: PrivateEventRecord.ContactChanged.new({ contact }) }));
    return contact;
  }

  async privateSharedServers(peer: string): Promise<SharedServerRecord[]> {
    this.enter('privateSharedServers', [peer]);
    const isKnown = typeof peer === 'string' && (this.privateContactsMap.has(peer) || peer === KAI_PEER || peer === MIRA_PEER || peer.startsWith('fake-peer-'));
    if (!isKnown) {
      return [];
    }
    return [...this.privateSharedServersData];
  }

  setPrivateSharedServers(servers: SharedServerRecord[]): void {
    this.privateSharedServersData = [...servers];
  }

  async privateMove(peer: string, serverKey: string): Promise<void> {
    this.enter('privateMove', [peer, serverKey]);
    const contact = this.privateContactsMap.get(peer);
    if (contact) {
      const updated = { ...contact, relayServerKey: serverKey };
      this.privateContactsMap.set(peer, updated);
      this.emit(MobileEvent.Private.new({ event: PrivateEventRecord.ContactChanged.new({ contact: updated }) }));
    }
  }

  async privateMoveToo(peer: string, messageId: string): Promise<void> {
    this.enter('privateMoveToo', [peer, messageId]);
    const list = this.privateMessagesMap.get(peer) ?? [];
    const msg = list.find((m) => m.id === messageId);
    if (msg && msg.serverKey) {
      await this.privateMove(peer, msg.serverKey);
    }
  }

  async privateTyping(peer: string): Promise<void> {
    this.enter('privateTyping', [peer]);
  }

  async privateMarkRead(peer: string): Promise<void> {
    this.enter('privateMarkRead', [peer]);
    const contact = this.privateContactsMap.get(peer);
    if (contact) {
      const updated = { ...contact, unread: 0 };
      this.privateContactsMap.set(peer, updated);
      this.emit(MobileEvent.Private.new({ event: PrivateEventRecord.ContactChanged.new({ contact: updated }) }));
    }
  }

  async privateSetMuted(peer: string, muted: boolean): Promise<void> {
    this.enter('privateSetMuted', [peer, muted]);
    const contact = this.privateContactsMap.get(peer);
    if (contact) {
      const updated = { ...contact, muted };
      this.privateContactsMap.set(peer, updated);
      this.emit(MobileEvent.Private.new({ event: PrivateEventRecord.ContactChanged.new({ contact: updated }) }));
    }
  }

  async privateHide(peer: string): Promise<void> {
    this.enter('privateHide', [peer]);
    const contact = this.privateContactsMap.get(peer);
    if (contact) {
      const updated = { ...contact, hidden: true };
      this.privateContactsMap.set(peer, updated);
      this.emit(MobileEvent.Private.new({ event: PrivateEventRecord.ContactChanged.new({ contact: updated }) }));
    }
  }

  async privateOwnDevices(): Promise<OwnDevicesRecord> {
    this.enter('privateOwnDevices', []);
    if (!this.privateOpened) throw new MobileError.NotInitialized();
    return {
      devices: [...this.privateOwnDevicesData.devices],
      hasChats: this.privateOwnDevicesData.hasChats,
    };
  }

  async privatePairingWords(deviceId: string): Promise<KeyWordsRecord> {
    this.enter('privatePairingWords', [deviceId]);
    return wordsForSeed(deviceId);
  }

  // As the core: the device must be listed, and the keys handed back must be
  // the ones its words were made from.
  private ownDevice(deviceId: string, keys: string): OwnDeviceState {
    const device = this.privateOwnDevicesData.devices.find((d) => d.deviceId === deviceId);
    if (!device) invalid("That device isn't one of yours.");
    if (wordsForSeed(deviceId).keys !== keys.toLowerCase()) invalid("That device's keys changed. Compare the words again.");
    return device.state;
  }

  private emitOwnDevices(): void {
    this.emit(MobileEvent.Private.new({ event: PrivateEventRecord.OwnDevicesChanged.new(this.privateOwnDevicesData) }));
  }

  private dropOwnDevice(deviceId: string): void {
    const devices = this.privateOwnDevicesData.devices.filter((d) => d.deviceId !== deviceId);
    this.privateOwnDevicesData = { ...this.privateOwnDevicesData, devices };
    this.emitOwnDevices();
  }

  async privateApproveDevice(deviceId: string, keys: string): Promise<void> {
    this.enter('privateApproveDevice', [deviceId, keys]);
    this.ownDevice(deviceId, keys);
    // The share is sent; the device leaves the list once a server lists it
    // with this device's chat key, after it took the share.
    setTimeout(() => this.dropOwnDevice(deviceId), APPROVED_LISTED_MS);
  }

  async privateAcceptKeysFrom(deviceId: string, matched: boolean, keys: string): Promise<void> {
    this.enter('privateAcceptKeysFrom', [deviceId, matched, keys]);
    const device = this.privateOwnDevicesData.devices.find((d) => d.deviceId === deviceId);
    // The core refuses a device that offered nothing, matched or not.
    if (device?.state !== OwnDeviceState.Offering) invalid("That device isn't one of yours.");
    if (!matched) {
      // The share is thrown away; the device stays listed with other keys.
      const devices = this.privateOwnDevicesData.devices.map((d) =>
        d.deviceId === deviceId ? { ...d, state: OwnDeviceState.Other } : d,
      );
      this.privateOwnDevicesData = { ...this.privateOwnDevicesData, devices };
      this.emitOwnDevices();
      return;
    }
    this.ownDevice(deviceId, keys);
    // This device takes the shared key: both now have it, so it's no longer listed.
    this.dropOwnDevice(deviceId);
  }

  async privateWords(peer: string, newKeys: boolean): Promise<KeyWordsRecord> {
    this.enter('privateWords', [peer, newKeys]);
    return wordsForSeed(`${peer}${newKeys ? 'new' : ''}`);
  }

  async privateVerify(peer: string, newKeys: boolean, matched: boolean, keys: string): Promise<void> {
    this.enter('privateVerify', [peer, newKeys, matched, keys]);
    const contact = this.privateContactsMap.get(peer);
    if (!contact) invalid("You haven't exchanged keys with them yet.");
    if (newKeys && !contact.newKeys) invalid("Their keys haven't changed.");
    if (wordsForSeed(`${peer}${newKeys ? 'new' : ''}`).keys !== keys.toLowerCase()) {
      invalid('The keys changed while you compared. Compare the words again.');
    }
    // As the core's trust::verify: a match on the new keys pins them; no
    // match leaves them offered.
    const pinNew = matched && newKeys;
    const updated = {
      ...contact,
      verification: matched ? PrivateVerification.Verified : PrivateVerification.Mismatch,
      newKeys: pinNew ? false : contact.newKeys,
      reachable: contact.reachable || pinNew,
    };
    this.privateContactsMap.set(peer, updated);
    this.emit(MobileEvent.Private.new({ event: PrivateEventRecord.ContactChanged.new({ contact: updated }) }));
  }

  async privateAcceptNewKeys(peer: string): Promise<void> {
    this.enter('privateAcceptNewKeys', [peer]);
    const contact = this.privateContactsMap.get(peer);
    if (!contact) invalid("You haven't exchanged keys with them yet.");
    if (!contact.newKeys) invalid("Their keys haven't changed.");
    // Pinned, unverified.
    const updated = { ...contact, newKeys: false, reachable: true, verification: PrivateVerification.Unverified };
    this.privateContactsMap.set(peer, updated);
    this.emit(MobileEvent.Private.new({ event: PrivateEventRecord.ContactChanged.new({ contact: updated }) }));
  }

  async privateRejectDevice(deviceId: string): Promise<void> {
    this.enter('privateRejectDevice', [deviceId]);
    if (!this.privateOwnDevicesData.devices.some((d) => d.deviceId === deviceId)) invalid("That device isn't one of yours.");
    this.dropOwnDevice(deviceId);
  }

  private info(secret: Uint8Array): IdentityInfo {
    const publicKeyHex = hex(secret);
    const short = publicKeyHex.slice(0, 16).toUpperCase();
    return { publicKeyHex, fingerprint: short.match(/.{4}/g)?.join('-') ?? short };
  }

  // Servers ------------------------------------------------------------

  serversList(): ServerEntry[] {
    this.enter('serversList', []);
    return [...this.servers];
  }

  async serverAdd(linkOrAddress: string, claimToken: string | undefined): Promise<AddServerResult> {
    this.enter('serverAdd', [linkOrAddress, claimToken]);
    const address = linkOrAddress.replace(/^opencords?:\/\//, '').split('/')[0] ?? linkOrAddress;
    if (!/^[^\s:]+:\d+$/.test(address)) invalid(`not an invite link or address: ${linkOrAddress}`);
    if (!this.trusted.has(address) && !linkOrAddress.includes('#fp=')) {
      return new AddServerResult.NeedsTrust({ address, fingerprint: 'ab12cd34ef56ab12cd34ef56ab12cd34ef56ab12cd34ef56ab12cd34ef56ab12' });
    }
    const [host = address, port = '7710'] = address.split(':');
    const server: ServerEntry = { key: address, name: host, host, port: Number(port), userId: SELF_ID };
    this.servers = [...this.servers.filter((entry) => entry.key !== address), server];
    this.connect(address);
    return new AddServerResult.Added({ server });
  }

  serverTrust(address: string, fingerprint: string): void {
    this.enter('serverTrust', [address, fingerprint]);
    this.trusted.add(address);
  }

  async serverRetryNow(serverKey: string): Promise<void> {
    this.enter('serverRetryNow', [serverKey]);
    this.requireServer(serverKey);
  }

  async serverRemove(serverKey: string): Promise<void> {
    this.enter('serverRemove', [serverKey]);
    this.requireServer(serverKey);
    this.servers = this.servers.filter((entry) => entry.key !== serverKey);
  }

  async profileUpdate(serverKey: string, displayName: string): Promise<UserRecord> {
    this.enter('profileUpdate', [serverKey, displayName]);
    this.requireConnected(serverKey);
    return { ...user(SELF_ID), displayName: checkName(displayName) };
  }

  async presenceUpdate(serverKey: string, status: PresenceStatusInput): Promise<void> {
    this.enter('presenceUpdate', [serverKey, status]);
    this.requireConnected(serverKey);
    const resolved = toPresenceStatus(status);
    this.emit(
      new MobileEvent.PresenceChanged({
        serverKey,
        presence: {
          userId: SELF_ID,
          status: resolved,
        },
      }),
    );
  }

  async avatarFile(serverKey: string, hash: string): Promise<string> {
    this.enter('avatarFile', [serverKey, hash]);
    return `/fake/avatars/${hash}.png`;
  }

  private ownAvatarPath: string | undefined = undefined;
  private ownAvatarHashVal: string | undefined = undefined;
  private cacheSizeBytes = 42 * 1024 * 1024; // 42 MB

  avatarSet(sourcePath: string | undefined): string | undefined {
    this.enter('avatarSet', [sourcePath]);
    this.ownAvatarPath = sourcePath;
    this.ownAvatarHashVal = sourcePath ? fakeHash(sourcePath) : undefined;
    for (const server of this.servers) {
      const selfMember = members().find((m) => m.user.id === SELF_ID);
      const updatedUser: UserRecord = {
        ...(selfMember?.user ?? user(SELF_ID)),
        avatarHash: this.ownAvatarHashVal,
      };
      const updatedMember = selfMember
        ? { ...selfMember, user: updatedUser }
        : {
            user: updatedUser,
            roleIds: [],
            joinedAtMs: 1_791_374_400_000,
          };
      this.emit(
        new MobileEvent.MemberUpserted({
          serverKey: server.key,
          member: updatedMember,
        }),
      );
    }
    return this.ownAvatarHashVal;
  }

  async avatarUpload(serverKey: string): Promise<UserRecord> {
    this.enter('avatarUpload', [serverKey]);
    this.requireConnected(serverKey);
    return {
      ...user(SELF_ID),
      avatarHash: this.ownAvatarHashVal,
    };
  }

  ownAvatar(): OwnAvatarRecord {
    this.enter('ownAvatar', []);
    return {
      hash: this.ownAvatarHashVal,
      file: this.ownAvatarPath,
    };
  }

  async cacheSize(): Promise<number> {
    this.enter('cacheSize', []);
    return this.cacheSizeBytes;
  }

  async cacheClear(): Promise<void> {
    this.enter('cacheClear', []);
    this.cacheSizeBytes = 0;
  }

  async logsExport(): Promise<string> {
    this.enter('logsExport', []);
    return '/fake/logs/opencord-current.log';
  }

  async logsCrashed(): Promise<string | null> {
    this.enter('logsCrashed', []);
    return null;
  }

  async inviteCreate(
    serverKey: string,
    maxUses?: number,
    expiresInS?: number,
  ): Promise<InviteRecord> {
    this.enter('inviteCreate', [serverKey, maxUses, expiresInS]);
    const code = 'AbC123';
    const now = this.now();
    const invite: InviteRecord = {
      code,
      link: 'opencord://fake.invite/AbC123',
      webLink: 'https://fake.invite/AbC123',
      domainId: undefined,
      createdBy: SELF_ID,
      createdAtMs: now,
      maxUses: maxUses ?? undefined,
      uses: 0,
      expiresAtMs: expiresInS ? now + expiresInS * 1000 : undefined,
    };
    const list = this.invites.get(serverKey) ?? [];
    list.push(invite);
    this.invites.set(serverKey, list);
    return invite;
  }

  async invitesFetch(serverKey: string): Promise<InviteRecord[]> {
    this.enter('invitesFetch', [serverKey]);
    return [...(this.invites.get(serverKey) ?? [])];
  }

  async inviteRevoke(serverKey: string, code: string): Promise<void> {
    this.enter('inviteRevoke', [serverKey, code]);
    const list = this.invites.get(serverKey) ?? [];
    this.invites.set(
      serverKey,
      list.filter((inv) => inv.code !== code),
    );
  }

  private micTestOn = false;
  private levelMeterOn = false;
  private micTestTimer: ReturnType<typeof setInterval> | null = null;
  private micTestPhase = 0;

  private updateMicTestTimer(): void {
    const running = this.micTestOn && this.levelMeterOn;
    if (running && !this.micTestTimer) {
      this.micTestTimer = setInterval(() => {
        this.micTestPhase += 0.2;
        const dbfs = -35 + 25 * Math.sin(this.micTestPhase);
        this.emit(new MobileEvent.InputLevel({ dbfs }));
      }, 100);
    } else if (!running && this.micTestTimer) {
      clearInterval(this.micTestTimer);
      this.micTestTimer = null;
    }
  }

  async micTestSet(on: boolean): Promise<void> {
    this.enter('micTestSet', [on]);
    this.micTestOn = on;
    this.updateMicTestTimer();
  }

  levelMeterSet(on: boolean): void {
    this.enter('levelMeterSet', [on]);
    this.levelMeterOn = on;
    this.updateMicTestTimer();
  }

  private audioSettings: PhoneAudioSettings = {
    noiseSuppression: NoiseSuppression.Standard,
    inputVolume: 1.0,
    outputVolume: 1.0,
  };

  audioSettingsApply(settings: PhoneAudioSettings): void {
    this.enter('audioSettingsApply', [settings]);
    this.audioSettings = settings;
  }

  cuePlay(cue: VoiceCueKind, volume: number): void {
    this.enter('cuePlay', [cue, volume]);
  }

  soundboardSetListening(volume: number, muted: boolean): void {
    this.enter('soundboardSetListening', [volume, muted]);
  }

  /** What the core sends as it connects: each fake server has its state. */
  private connect(serverKey: string): void {
    this.emit(new MobileEvent.Connection({ serverKey, state: new ConnectionRecord.Connecting() }));
    if (serverKey === RUST_CLUB) {
      this.emit(
        new MobileEvent.Connection({
          serverKey,
          state: new ConnectionRecord.Reconnecting({ attempt: 2, retryInMs: 5000 }),
        }),
      );
      return;
    }
    if (serverKey === WEEKEND_RAID) {
      this.emit(
        new MobileEvent.Connection({
          serverKey,
          state: new ConnectionRecord.Failed({
            reason: FailureKind.Rejected,
            message: 'not a member',
            expectedFingerprint: undefined,
            presentedFingerprint: undefined,
          }),
        }),
      );
      return;
    }
    this.emit(
      new MobileEvent.Connection({ serverKey, state: new ConnectionRecord.Connected() }),
      new MobileEvent.Ready({ snapshot: { ...snapshot(serverKey), ...this.admin.overlay(serverKey), ...this.voiceOverlay(serverKey), selfUser: { ...user(SELF_ID), displayName: this.name } } }),
    );
    if (this.live && serverKey === NIGHT_OWLS && this.scenario === 'default') {
      this.emit(
        new MobileEvent.MusicUpload({
          serverKey,
          channelId: CHANNELS.lounge,
          uploadId: 'fake-u1',
          filename: 'ambient_sunset.flac',
          sentBytes: 12_500_000,
          totalBytes: 25_000_000,
          phase: new UploadPhaseRecord.Uploading(),
        }),
        new MobileEvent.MusicUpload({
          serverKey,
          channelId: CHANNELS.lounge,
          uploadId: 'fake-u2',
          filename: 'theme_music.wav',
          sentBytes: 15_000_000,
          totalBytes: 15_000_000,
          phase: new UploadPhaseRecord.Processing(),
        }),
        new MobileEvent.MusicUpload({
          serverKey,
          channelId: CHANNELS.lounge,
          uploadId: 'fake-u3',
          filename: 'damaged_sample.mp3',
          sentBytes: 4_200_000,
          totalBytes: 4_200_000,
          phase: new UploadPhaseRecord.Failed({ message: 'Corrupted audio stream' }),
        }),
      );
    }
  }

  private requireServer(serverKey: string): void {
    if (!this.servers.some((entry) => entry.key === serverKey)) throw new MobileError.UnknownServer();
  }

  private requireConnected(serverKey: string): void {
    this.requireServer(serverKey);
    if (serverKey === RUST_CLUB || serverKey === WEEKEND_RAID) throw new MobileError.NotConnected();
  }

  // Chat ---------------------------------------------------------------

  async commandExecute(
    serverKey: string,
    channelId: string,
    name: string,
    source: string,
    options: CommandOptionValueRecord[],
    nonce: string,
  ): Promise<CommandOutcomeRecord> {
    this.enter('commandExecute', [serverKey, channelId, name, source, options, nonce]);
    this.requireConnected(serverKey);
    this.emit(
      new MobileEvent.EphemeralReceived({
        serverKey,
        note: { channelId, nonce, content: `Ran /${name}`, state: CommandRunStateRecord.Answered },
      }),
    );
    return { messageId: undefined, ephemeral: true };
  }

  async commandAutocomplete(
    serverKey: string,
    channelId: string,
    name: string,
    source: string,
    option: string,
    value: string,
  ): Promise<CommandChoiceRecord[]> {
    this.enter('commandAutocomplete', [serverKey, channelId, name, source, option, value]);
    this.requireConnected(serverKey);
    return [
      { name: `${value} one`, value: `${value}-1`, artworkId: '' },
      { name: `${value} two`, value: `${value}-2`, artworkId: '' },
    ];
  }

  async messagesFetch(serverKey: string, channelId: string, before: string | undefined, limit: number): Promise<MessageRecord[]> {
    this.enter('messagesFetch', [serverKey, channelId, before, limit]);
    this.requireConnected(serverKey);
    const all = this.messages.get(this.key(serverKey, channelId)) ?? [];
    const older = before === undefined ? all : all.filter((message) => compareIds(message.id, before) < 0);
    return older.slice(-Math.min(Math.max(limit, 1), 100)).reverse();
  }

  async messageSend(serverKey: string, channelId: string, content: string, nonce: string): Promise<MessageRecord> {
    this.enter('messageSend', [serverKey, channelId, content, nonce]);
    this.requireConnected(serverKey);
    const text = content.trim();
    if (text.length === 0) invalid('message must not be empty');
    if ([...text].length > MESSAGE_MAX_CHARS) invalid(`message must be at most ${MESSAGE_MAX_CHARS} characters`);
    if (text === 'fail') throw new MobileError.Server({ code: 'internal', message: 'failed to send', retryAfterMs: undefined });
    return this.post(serverKey, channelId, text, nonce, []);
  }

  async messageSendFiles(
    serverKey: string,
    channelId: string,
    content: string,
    nonce: string,
    files: OutgoingFileRecord[],
  ): Promise<MessageRecord> {
    this.enter('messageSendFiles', [serverKey, channelId, content, nonce, files]);
    this.requireConnected(serverKey);
    files.forEach((_, index) => {
      this.emit(
        new MobileEvent.SendProgress({ serverKey, nonce, index, sentBytes: 1000, totalBytes: 1000, phase: new UploadPhaseRecord.Done() }),
      );
    });
    const attachments = files.map((file) => {
      const filename = file.filename || (file.path.split('/').pop() ?? 'file');
      const image = /\.(png|jpe?g|gif|webp)$/i.test(filename);
      return {
        id: String(this.id()),
        filename,
        contentType: image ? 'image/jpeg' : 'application/octet-stream',
        sizeBytes: 1000,
        kind: image ? AttachmentKind.Image : AttachmentKind.File,
        width: image ? 1200 : undefined,
        height: image ? 900 : undefined,
        hasThumbnail: image,
        thumbnailWidth: image ? 400 : undefined,
        thumbnailHeight: image ? 300 : undefined,
        waveform: [],
        animated: false,
      };
    });
    return this.post(serverKey, channelId, content.trim(), nonce, attachments);
  }

  sendCancel(serverKey: string, nonce: string): void {
    this.enter('sendCancel', [serverKey, nonce]);
  }

  async messageEdit(serverKey: string, messageId: string, content: string): Promise<MessageRecord> {
    this.enter('messageEdit', [serverKey, messageId, content]);
    this.requireConnected(serverKey);
    const found = this.find(serverKey, messageId);
    const edited: MessageRecord = { ...found.message, content: content.trim(), editedAtMs: this.now() };
    found.list[found.index] = edited;
    this.emit(new MobileEvent.MessageUpdated({ serverKey, message: edited }));
    return edited;
  }

  async messageDelete(serverKey: string, messageId: string): Promise<void> {
    this.enter('messageDelete', [serverKey, messageId]);
    this.requireConnected(serverKey);
    const found = this.find(serverKey, messageId);
    found.list.splice(found.index, 1);
    this.emit(new MobileEvent.MessageDeleted({ serverKey, channelId: found.message.channelId, messageId }));
  }

  async typingStart(serverKey: string, channelId: string): Promise<void> {
    this.enter('typingStart', [serverKey, channelId]);
    this.requireConnected(serverKey);
  }

  async attachmentFile(serverKey: string, attachmentId: string, variant: AttachmentVariant): Promise<string> {
    this.enter('attachmentFile', [serverKey, attachmentId, variant]);
    if (this.files) return this.files(attachmentId, variant);
    if (attachmentId.endsWith('.mp4') || attachmentId === '50010' || attachmentId.includes('mp4')) {
      return '/data/user/0/dev.opencord.mobile/cache/demo.mp4';
    }
    if (attachmentId.endsWith('.mp3') || attachmentId === '50011' || attachmentId.includes('mp3')) {
      return '/data/user/0/dev.opencord.mobile/cache/song.mp3';
    }
    if (attachmentId.endsWith('.txt') || attachmentId === '50012' || attachmentId.includes('txt')) {
      return '/data/user/0/dev.opencord.mobile/cache/sample.txt';
    }
    if (attachmentId.endsWith('1') || attachmentId.endsWith('8')) {
      return '/data/user/0/dev.opencord.mobile/cache/aurora.png';
    }
    return '/data/user/0/dev.opencord.mobile/cache/sunset.png';
  }

  private post(
    serverKey: string,
    channelId: string,
    content: string,
    nonce: string,
    attachments: MessageRecord['attachments'],
  ): MessageRecord {
    const message: MessageRecord = {
      id: String(this.id()),
      channelId,
      authorId: SELF_ID,
      content,
      createdAtMs: this.now(),
      nonce,
      attachments,
    };
    const key = this.key(serverKey, channelId);
    this.messages.set(key, [...(this.messages.get(key) ?? []), message]);
    this.emit(new MobileEvent.MessageCreated({ serverKey, message }));
    return message;
  }

  private find(serverKey: string, messageId: string): { list: MessageRecord[]; index: number; message: MessageRecord } {
    for (const [key, list] of this.messages) {
      if (!key.startsWith(`${serverKey}/`)) continue;
      const index = list.findIndex((message) => message.id === messageId);
      const message = list[index];
      if (message) return { list, index, message };
    }
    throw new MobileError.Server({ code: 'not_found', message: 'no such message', retryAfterMs: undefined });
  }

  // Voice --------------------------------------------------------------

  async voiceJoin(serverKey: string, channelId: string): Promise<VoiceStateRecord> {
    this.enter('voiceJoin', [serverKey, channelId]);
    this.requireConnected(serverKey);
    if (this.voice && this.voiceServer) await this.voiceLeave();
    const state: VoiceStateRecord = {
      userId: SELF_ID,
      channelId,
      thisDevice: true,
      selfMute: false,
      selfDeaf: false,
      serverMute: false,
      serverDeaf: false,
    };
    this.voice = state;
    this.voiceServer = serverKey;
    this.emit(
      new MobileEvent.VoiceStateChanged({ serverKey, state }),
      new MobileEvent.VoiceLink({ serverKey, channelId, state: new VoiceLinkState.AwaitingEndpoint() }),
      new MobileEvent.VoiceLink({ serverKey, channelId, state: new VoiceLinkState.Connected() }),
    );
    this.startStats(serverKey, channelId);
    this.fakeCameras(serverKey, channelId);
    return state;
  }

  /** Tracks the fake has put on screen (they end when the call does). */
  private liveTracks: { channelId: string; userId: string; trackId: string }[] = [];

  /** The lounge has two cameras on (the video tiles' fake: their view ids draw a test pattern). */
  private fakeCameras(serverKey: string, channelId: string): void {
    if (serverKey !== NIGHT_OWLS || channelId !== CHANNELS.lounge) return;
    const cameras = ['1001', '1002'].map((userId, index) => ({ channelId, userId, trackId: `camera-${userId}`, viewId: String(501 + index) }));
    this.liveTracks.push(...cameras.map(({ viewId: _view, ...track }) => track));
    this.emit(
      ...cameras.map(
        (camera) => new MobileEvent.VideoTrackAdded({ serverKey, ...camera, kind: VideoTrackKindRecord.Camera, width: 640, height: 360 }),
      ),
    );
  }

  async voiceLeave(): Promise<void> {
    this.enter('voiceLeave', []);
    if (!this.voice || !this.voiceServer) return;
    const state: VoiceStateRecord = { ...this.voice, channelId: undefined };
    const serverKey = this.voiceServer;
    this.voice = null;
    this.voiceServer = null;
    this.stopStats();
    const ended = this.liveTracks;
    this.liveTracks = [];
    this.emit(
      new MobileEvent.VoiceStateChanged({ serverKey, state }),
      ...ended.map((track) => new MobileEvent.VideoTrackRemoved({ serverKey, ...track })),
    );
  }

  /** What a Ready after moderation carries: the others' voice states as changed. */
  private voiceOverlay(serverKey: string): Partial<ServerSnapshot> {
    const map = this.others.get(serverKey);
    return map ? { voiceStates: [...map.values()] } : {};
  }

  private startStats(serverKey: string, channelId: string): void {
    this.stopStats();
    if (this.statsMs <= 0) return;
    this.statsTimer = setInterval(() => {
      this.emit(
        new MobileEvent.ConnectionStats({
          serverKey,
          channelId,
          stats: {
            pingMs: 30 + Math.floor(Math.random() * 61),
            jitterMs: 2,
            lossInPercent: 0,
            lossOutPercent: 0,
            bitrateIn: 48_000,
            bitrateOut: 32_000,
            voiceNode: 'voice.fake:7000',
          },
        }),
      );
    }, this.statsMs);
  }

  private stopStats(): void {
    if (this.statsTimer) clearInterval(this.statsTimer);
    this.statsTimer = null;
  }

  // Moderating a call (phone P5): the fake doesn't check who may; the phone hides what its user may not.

  private voiceOf(serverKey: string, userId: string): VoiceStateRecord {
    let map = this.others.get(serverKey);
    if (!map) {
      map = new Map(snapshot(serverKey).voiceStates.map((state) => [state.userId, state]));
      this.others.set(serverKey, map);
    }
    const state = map.get(userId);
    if (!state || state.channelId === undefined) {
      throw new MobileError.Server({ code: 'not_in_voice', message: 'that member is not in a voice channel', retryAfterMs: undefined });
    }
    return state;
  }

  private changeOther(serverKey: string, userId: string, change: Partial<VoiceStateRecord>): void {
    const state = { ...this.voiceOf(serverKey, userId), ...change };
    this.others.get(serverKey)?.set(userId, state);
    this.emit(new MobileEvent.VoiceStateChanged({ serverKey, state }));
  }

  async serverMute(serverKey: string, userId: string, value: boolean): Promise<void> {
    this.enter('serverMute', [serverKey, userId, value]);
    this.requireConnected(serverKey);
    this.changeOther(serverKey, userId, { serverMute: value });
  }

  async serverDeafen(serverKey: string, userId: string, value: boolean): Promise<void> {
    this.enter('serverDeafen', [serverKey, userId, value]);
    this.requireConnected(serverKey);
    this.changeOther(serverKey, userId, { serverDeaf: value });
  }

  async moveMember(serverKey: string, userId: string, channelId: string): Promise<void> {
    this.enter('moveMember', [serverKey, userId, channelId]);
    this.requireConnected(serverKey);
    this.changeOther(serverKey, userId, { channelId });
  }

  async disconnectMember(serverKey: string, userId: string): Promise<void> {
    this.enter('disconnectMember', [serverKey, userId]);
    this.requireConnected(serverKey);
    this.changeOther(serverKey, userId, { channelId: undefined });
  }

  prioritySpeakerSet(held: boolean): void {
    this.enter('prioritySpeakerSet', [held]);
    this.prioritySpeakerHeld = held;
  }

  /** What the last `prioritySpeakerSet` said; tests read it. */
  prioritySpeakerHeld = false;

  async musicBlocks(serverKey: string): Promise<MusicBlockRecord[]> {
    this.enter('musicBlocks', [serverKey]);
    this.requireConnected(serverKey);
    return this.musicBlocked.get(serverKey) ?? [];
  }

  async blockFromMusic(serverKey: string, userId: string, blocked: boolean, reason: string): Promise<MusicBlockRecord[]> {
    this.enter('blockFromMusic', [serverKey, userId, blocked, reason]);
    this.requireConnected(serverKey);
    const rest = (this.musicBlocked.get(serverKey) ?? []).filter((block) => block.userId !== userId);
    const next = blocked ? [...rest, { userId, reason, blockedBy: SELF_ID, createdAtMs: this.now() }] : rest;
    this.musicBlocked.set(serverKey, next);
    return next;
  }

  // Managing plugins (phone P6) -------------------------------------------

  async fetchPlugins(serverKey: string): Promise<PluginRecord[]> {
    this.enter('fetchPlugins', [serverKey]);
    this.requireConnected(serverKey);
    return this.plugins.fetchPlugins(serverKey);
  }

  async fetchPluginReviews(serverKey: string): Promise<PluginReviewRecord[]> {
    this.enter('fetchPluginReviews', [serverKey]);
    this.requireConnected(serverKey);
    return this.plugins.fetchPluginReviews(serverKey);
  }

  async uploadPluginPackageFile(serverKey: string, path: string): Promise<PluginReviewRecord> {
    this.enter('uploadPluginPackageFile', [serverKey, path]);
    this.requireConnected(serverKey);
    return this.plugins.uploadPluginPackageFile(serverKey, path);
  }

  async confirmPluginReview(serverKey: string, reviewId: string, granted: string[], config: PluginConfigValueRecord[], acceptLicense: boolean): Promise<PluginRecord> {
    this.enter('confirmPluginReview', [serverKey, reviewId, granted, config, acceptLicense]);
    this.requireConnected(serverKey);
    return this.plugins.confirmPluginReview(serverKey, reviewId, granted, config, acceptLicense);
  }

  async discardPluginReview(serverKey: string, reviewId: string): Promise<void> {
    this.enter('discardPluginReview', [serverKey, reviewId]);
    this.requireConnected(serverKey);
    return this.plugins.discardPluginReview(serverKey, reviewId);
  }

  async setPluginPermissions(serverKey: string, pluginId: string, granted: string[]): Promise<PluginRecord> {
    this.enter('setPluginPermissions', [serverKey, pluginId, granted]);
    this.requireConnected(serverKey);
    return this.plugins.setPluginPermissions(serverKey, pluginId, granted);
  }

  async setPluginConfig(serverKey: string, pluginId: string, config: PluginConfigValueRecord[]): Promise<PluginRecord> {
    this.enter('setPluginConfig', [serverKey, pluginId, config]);
    this.requireConnected(serverKey);
    return this.plugins.setPluginConfig(serverKey, pluginId, config);
  }

  async setPluginRunning(serverKey: string, pluginId: string, running: boolean): Promise<PluginRecord> {
    this.enter('setPluginRunning', [serverKey, pluginId, running]);
    this.requireConnected(serverKey);
    return this.plugins.setPluginRunning(serverKey, pluginId, running);
  }

  async restartPlugin(serverKey: string, pluginId: string): Promise<PluginRecord> {
    this.enter('restartPlugin', [serverKey, pluginId]);
    this.requireConnected(serverKey);
    return this.plugins.restartPlugin(serverKey, pluginId);
  }

  async uninstallPlugin(serverKey: string, pluginId: string, deleteData: boolean): Promise<void> {
    this.enter('uninstallPlugin', [serverKey, pluginId, deleteData]);
    this.requireConnected(serverKey);
    return this.plugins.uninstallPlugin(serverKey, pluginId, deleteData);
  }

  async fetchPluginLog(serverKey: string, pluginId: string, before: number | undefined, limit: number): Promise<PluginLogLineRecord[]> {
    this.enter('fetchPluginLog', [serverKey, pluginId, before, limit]);
    this.requireConnected(serverKey);
    return this.plugins.fetchPluginLog(serverKey, pluginId, before, limit);
  }

  async watchPluginLog(serverKey: string, pluginId: string, watch: boolean): Promise<void> {
    this.enter('watchPluginLog', [serverKey, pluginId, watch]);
    return this.plugins.watchPluginLog(serverKey, pluginId, watch);
  }

  async createPluginChannel(serverKey: string, pluginId: string, typeKey: string, name: string, topic: string | undefined, parentId: string | undefined): Promise<ChannelRecord> {
    this.enter('createPluginChannel', [serverKey, pluginId, typeKey, name, topic, parentId]);
    this.requireConnected(serverKey);
    return this.plugins.createPluginChannel(serverKey, pluginId, typeKey, name, topic, parentId);
  }

  voiceSetMute(muted: boolean): void {
    this.enter('voiceSetMute', [muted]);
    this.updateVoice({ selfMute: muted });
  }

  voiceSetDeaf(deafened: boolean): void {
    this.enter('voiceSetDeaf', [deafened]);
    this.updateVoice({ selfDeaf: deafened });
  }

  videoSetWants(wants: VideoWantRecord[]): void {
    this.enter('videoSetWants', [wants]);
  }

  videoSupport(): VideoSupportRecord {
    this.enter('videoSupport', []);
    return { receive: true, camera: true, screen: false, screenReason: undefined, screenSound: false };
  }

  async cameraStart(): Promise<CameraStartedRecord> {
    this.enter('cameraStart', []);
    const serverKey = this.voiceServer;
    const voice = this.voice;
    if (!serverKey || !voice?.channelId) throw new Error('not in a call');
    // As on the phone: your own camera has a preview view, not a track announced to the app.
    return { trackId: 'camera-self', viewId: undefined, width: 640, height: 360 };
  }

  cameraStop(): void {
    this.enter('cameraStop', []);
  }

  async screenShareStart(request: ScreenShareRequestRecord, width: number, height: number): Promise<ScreenShareStartedRecord> {
    this.enter('screenShareStart', [request, width, height]);
    const serverKey = this.voiceServer;
    const voice = this.voice;
    if (!serverKey || !voice?.channelId) throw new Error('not in a call');
    // As on the phone: your own share is not announced to the app as a track.
    return { streamKey: `stream:${voice.channelId}:${SELF_ID}`, trackId: 'screen-self', width, height };
  }

  async screenShareStop(): Promise<void> {
    this.enter('screenShareStop', []);
  }

  async streamWatch(streamKey: string, watching: boolean): Promise<void> {
    this.enter('streamWatch', [streamKey, watching]);
    const serverKey = this.voiceServer;
    const stream = serverKey ? snapshot(serverKey).streams.find((entry) => entry.streamKey === streamKey) : undefined;
    if (!serverKey || !stream) return;
    const track = { channelId: stream.channelId, userId: stream.userId, trackId: `screen-${stream.userId}` };
    if (watching) {
      if (!this.liveTracks.some((live) => live.trackId === track.trackId)) this.liveTracks.push(track);
      this.emit(new MobileEvent.VideoTrackAdded({ serverKey, ...track, kind: VideoTrackKindRecord.Screen, viewId: '503', width: 1280, height: 720 }));
    } else {
      this.liveTracks = this.liveTracks.filter((live) => live.trackId !== track.trackId);
      this.emit(new MobileEvent.VideoTrackRemoved({ serverKey, ...track }));
    }
  }

  setStreamVolume(serverKey: string, userId: string, volume: number): void {
    this.enter('setStreamVolume', [serverKey, userId, volume]);
  }

  setStreamMute(serverKey: string, userId: string, muted: boolean): void {
    this.enter('setStreamMute', [serverKey, userId, muted]);
  }

  voiceSetUserVolume(serverKey: string, userId: string, volume: number): void {
    this.enter('voiceSetUserVolume', [serverKey, userId, volume]);
  }

  voiceSetUserLocalMute(serverKey: string, userId: string, muted: boolean): void {
    this.enter('voiceSetUserLocalMute', [serverKey, userId, muted]);
  }

  private updateVoice(change: Partial<VoiceStateRecord>): void {
    if (!this.voice || !this.voiceServer) return;
    this.voice = { ...this.voice, ...change };
    this.emit(new MobileEvent.VoiceStateChanged({ serverKey: this.voiceServer, state: this.voice }));
  }

  private speaking = false;
  private toggleSpeaking(): void {
    this.speaking = !this.speaking;
    this.emit(
      new MobileEvent.Speaking({
        serverKey: NIGHT_OWLS,
        channelId: CHANNELS.lounge,
        changes: [{ userId: '1001', speaking: this.speaking }],
      }),
    );
  }

  // Music --------------------------------------------------------------

  async musicSettings(serverKey: string): Promise<MusicSettingsRecord> {
    this.enter('musicSettings', [serverKey]);
    this.requireConnected(serverKey);
    return musicSettings();
  }

  async musicSubscribe(serverKey: string, channelId: string): Promise<MusicSessionRecord> {
    this.enter('musicSubscribe', [serverKey, channelId]);
    this.requireConnected(serverKey);
    return this.session(serverKey, channelId);
  }

  async musicUnsubscribe(serverKey: string, channelId: string): Promise<void> {
    this.enter('musicUnsubscribe', [serverKey, channelId]);
  }

  async musicSearch(serverKey: string, channelId: string, query: string, source: string): Promise<MusicSearchResultsRecord> {
    this.enter('musicSearch', [serverKey, channelId, query, source]);
    this.requireConnected(serverKey);
    const words = query.trim().toLowerCase();
    if (words.length === 0 || words.length > 200) {
      throw new MobileError.Server({ code: 'invalid_argument', message: 'a search is 1 to 200 characters', retryAfterMs: undefined });
    }
    const found = catalogue
      .map((track, index) => ({ resultId: `r-${index}`, track }))
      .filter(({ track }) => `${track.title} ${track.artist}`.toLowerCase().includes(words))
      .sort((a, b) => Number(a.track.source === 'local') - Number(b.track.source === 'local'));
    return { results: found, playlist: undefined };
  }

  async musicEnqueue(
    serverKey: string,
    channelId: string,
    resultIds: string[],
    historyItemIds: string[],
    beforeItemId: string | undefined,
    placement: MusicPlacement,
  ): Promise<MusicSessionRecord> {
    this.enter('musicEnqueue', [serverKey, channelId, resultIds, historyItemIds, beforeItemId, placement]);
    const current = this.session(serverKey, channelId);
    const fromResults = resultIds.flatMap((resultId) => {
      const track = catalogue[Number(resultId.replace('r-', ''))];
      return track ? [item(track, SELF_ID, this.now())] : [];
    });
    const fromHistory = historyItemIds.flatMap((itemId) => {
      const old = current.history.find((entry) => entry.itemId === itemId);
      return old ? [item(old.track, SELF_ID, this.now())] : [];
    });
    const added = [...fromResults, ...fromHistory];
    let queue = [...current.queue];
    if (placement === MusicPlacement.Next) queue = [...added, ...queue];
    else if (placement === MusicPlacement.Now) {
      const [first, ...rest] = added;
      return this.change(serverKey, channelId, {
        nowPlaying: first,
        queue: [...rest, ...queue],
        state: MusicPlayState.Playing,
        positionMs: 0,
        anchorMs: this.now(),
      });
    } else if (beforeItemId) {
      const at = queue.findIndex((entry) => entry.itemId === beforeItemId);
      queue.splice(at < 0 ? queue.length : at, 0, ...added);
    } else queue = [...queue, ...added];
    return this.change(serverKey, channelId, { queue });
  }

  async musicPlayback(
    serverKey: string,
    channelId: string,
    action: MusicAction,
    positionMs: number | undefined,
    expectedItemId: string | undefined,
  ): Promise<MusicSessionRecord> {
    this.enter('musicPlayback', [serverKey, channelId, action, positionMs, expectedItemId]);
    const current = this.session(serverKey, channelId);
    if (expectedItemId !== undefined && current.nowPlaying?.itemId !== expectedItemId) return current;
    const now = this.now();
    const at = this.positionAt(current, now);
    switch (action) {
      case MusicAction.Pause:
        return this.change(serverKey, channelId, { state: MusicPlayState.Paused, positionMs: at, anchorMs: now });
      case MusicAction.Resume:
        return this.change(serverKey, channelId, { state: MusicPlayState.Playing, positionMs: at, anchorMs: now });
      case MusicAction.Seek:
        return this.change(serverKey, channelId, { positionMs: positionMs ?? 0, anchorMs: now });
      case MusicAction.Stop:
        return this.change(serverKey, channelId, { state: MusicPlayState.Idle, nowPlaying: undefined, queue: [], positionMs: 0 });
      case MusicAction.Next: {
        const [next, ...rest] = current.queue;
        const played: MusicQueueItemRecord[] = current.nowPlaying ? [current.nowPlaying, ...current.history] : current.history;
        return this.change(serverKey, channelId, {
          nowPlaying: next,
          queue: rest,
          history: played.slice(0, 50),
          state: next ? MusicPlayState.Playing : MusicPlayState.Idle,
          positionMs: 0,
          anchorMs: now,
          skipVotes: [],
        });
      }
      case MusicAction.Previous: {
        const [previous, ...older] = current.history;
        if (!previous) return this.change(serverKey, channelId, { positionMs: 0, anchorMs: now });
        const queue = current.nowPlaying ? [current.nowPlaying, ...current.queue] : current.queue;
        return this.change(serverKey, channelId, { nowPlaying: previous, history: older, queue, positionMs: 0, anchorMs: now });
      }
    }
  }

  async musicSetMode(
    serverKey: string,
    channelId: string,
    repeat: MusicRepeat | undefined,
    shuffle: boolean | undefined,
  ): Promise<MusicSessionRecord> {
    this.enter('musicSetMode', [serverKey, channelId, repeat, shuffle]);
    const current = this.session(serverKey, channelId);
    return this.change(serverKey, channelId, { repeat: repeat ?? current.repeat, shuffle: shuffle ?? current.shuffle });
  }

  async musicQueueMove(serverKey: string, channelId: string, itemId: string, beforeItemId: string | undefined): Promise<MusicSessionRecord> {
    this.enter('musicQueueMove', [serverKey, channelId, itemId, beforeItemId]);
    const queue = [...this.session(serverKey, channelId).queue];
    const from = queue.findIndex((entry) => entry.itemId === itemId);
    const [moved] = from < 0 ? [] : queue.splice(from, 1);
    if (moved) {
      const to = beforeItemId === undefined ? -1 : queue.findIndex((entry) => entry.itemId === beforeItemId);
      queue.splice(to < 0 ? queue.length : to, 0, moved);
    }
    return this.change(serverKey, channelId, { queue });
  }

  async musicQueueRemove(serverKey: string, channelId: string, itemIds: string[]): Promise<MusicSessionRecord> {
    this.enter('musicQueueRemove', [serverKey, channelId, itemIds]);
    const queue = this.session(serverKey, channelId).queue.filter((entry) => !itemIds.includes(entry.itemId));
    return this.change(serverKey, channelId, { queue });
  }

  async musicQueueClear(serverKey: string, channelId: string): Promise<MusicSessionRecord> {
    this.enter('musicQueueClear', [serverKey, channelId]);
    return this.change(serverKey, channelId, { queue: [] });
  }

  async musicVoteSkip(serverKey: string, channelId: string, expectedItemId: string): Promise<MusicSessionRecord> {
    this.enter('musicVoteSkip', [serverKey, channelId, expectedItemId]);
    const current = this.session(serverKey, channelId);
    if (current.nowPlaying?.itemId !== expectedItemId) return current;
    const skipVotes = [...new Set([...current.skipVotes, SELF_ID])];
    return this.change(serverKey, channelId, { skipVotes });
  }

  musicSetListening(volume: number, muted: boolean, duck: boolean): void {
    this.enter('musicSetListening', [volume, muted, duck]);
  }

  async musicArtwork(serverKey: string, artworkId: string, size: number): Promise<string> {
    this.enter('musicArtwork', [serverKey, artworkId, size]);
    return `/fake/artwork/${artworkId}-${size}.jpg`;
  }

  async musicUploadSong(serverKey: string, channelId: string, uploadId: string, path: string, playNow: boolean): Promise<void> {
    this.enter('musicUploadSong', [serverKey, channelId, uploadId, path, playNow]);
    this.requireConnected(serverKey);
    const filename = path.split('/').pop() ?? path;
    const upload: Upload = { serverKey, cancelled: false };
    this.uploads.set(uploadId, upload);
    const totalBytes = 4_000_000;
    const progress = (phase: UploadPhaseRecord, sentBytes: number) =>
      this.emit(new MobileEvent.MusicUpload({ serverKey, channelId, uploadId, filename, sentBytes, totalBytes, phase }));
    const step = () => new Promise<void>((resolve) => setTimeout(resolve, this.uploadStepMs));
    try {
      progress(new UploadPhaseRecord.Preparing(), 0);
      for (const sent of [0, totalBytes / 2, totalBytes]) {
        await step();
        if (upload.cancelled) {
          progress(new UploadPhaseRecord.Cancelled(), sent);
          throw new MobileError.Cancelled();
        }
        progress(new UploadPhaseRecord.Uploading(), sent);
      }
      await step();
      progress(new UploadPhaseRecord.Processing(), totalBytes);
      if (filename === 'fail.mp3') {
        const message = "That file isn't a song this server can play.";
        progress(new UploadPhaseRecord.Failed({ message }), totalBytes);
        throw new MobileError.Server({ code: 'invalid_argument', message, retryAfterMs: undefined });
      }
      const title = filename.replace(/\.[^.]+$/, '');
      const queued = item({ ...track(title, this.name, 180_000, true), title }, SELF_ID, this.now());
      const current = this.session(serverKey, channelId);
      this.change(serverKey, channelId, playNow ? { nowPlaying: queued, state: MusicPlayState.Playing } : { queue: [...current.queue, queued] });
      progress(new UploadPhaseRecord.Done(), totalBytes);
    } finally {
      this.uploads.delete(uploadId);
    }
  }

  musicCancelSong(serverKey: string, uploadId: string): void {
    this.enter('musicCancelSong', [serverKey, uploadId]);
    const upload = this.uploads.get(uploadId);
    if (upload) upload.cancelled = true;
  }

  private session(serverKey: string, channelId: string): MusicSessionRecord {
    const key = this.key(serverKey, channelId);
    const existing = this.sessions.get(key);
    if (existing) return existing;
    const fresh = { ...session(channelId, this.now()), state: MusicPlayState.Idle, nowPlaying: undefined, queue: [], history: [] };
    this.sessions.set(key, fresh);
    return fresh;
  }

  /** A new version of the session, sent as the core sends it. */
  private change(serverKey: string, channelId: string, change: Partial<MusicSessionRecord>): MusicSessionRecord {
    const current = this.session(serverKey, channelId);
    const next: MusicSessionRecord = { ...current, ...change, version: current.version + 1 };
    this.sessions.set(this.key(serverKey, channelId), next);
    this.emit(new MobileEvent.MusicSession({ serverKey, session: next }));
    return next;
  }

  private positionAt(current: MusicSessionRecord, now: number): number {
    const elapsed = current.state === MusicPlayState.Playing && now > current.anchorMs ? now - current.anchorMs : 0;
    const length = current.nowPlaying?.track.durationMs ?? 0;
    const at = current.positionMs + elapsed;
    return length > 0 && at > length ? length : at;
  }

  // Plumbing -----------------------------------------------------------

  private key(serverKey: string, channelId: string): string {
    return `${serverKey}/${channelId}`;
  }

  private id(): number {
    this.nextId += 1;
    return this.nextId;
  }

  // Running a server (phone P4) -------------------------------------------

  async updateServer(serverKey: string, changes: ServerChangesRecord): Promise<void> {
    this.enter('updateServer', [serverKey, changes]);
    this.admin.updateServer(serverKey, changes);
  }

  async setServerIcon(serverKey: string, source: string | undefined): Promise<void> {
    this.enter('setServerIcon', [serverKey, source]);
    this.admin.setServerIcon(serverKey, source);
  }

  async createChannel(serverKey: string, kind: ChannelKind, name: string, topic: string | undefined, parentId: string | undefined): Promise<ChannelRecord> {
    this.enter('createChannel', [serverKey, kind, name, topic, parentId]);
    return this.admin.createChannel(serverKey, kind, name, topic, parentId);
  }

  async updateChannel(serverKey: string, channelId: string, changes: ChannelChangesRecord): Promise<void> {
    this.enter('updateChannel', [serverKey, channelId, changes]);
    this.admin.updateChannel(serverKey, channelId, changes);
  }

  async deleteChannel(serverKey: string, channelId: string): Promise<void> {
    this.enter('deleteChannel', [serverKey, channelId]);
    this.admin.deleteChannel(serverKey, channelId);
  }

  async reorderChannels(serverKey: string, positions: ChannelPositionRecord[]): Promise<void> {
    this.enter('reorderChannels', [serverKey, positions]);
    this.admin.reorderChannels(serverKey, positions);
  }

  async setChannelOverwrite(serverKey: string, channelId: string, overwrite: OverwriteRecord): Promise<void> {
    this.enter('setChannelOverwrite', [serverKey, channelId, overwrite]);
    this.admin.setChannelOverwrite(serverKey, channelId, overwrite);
  }

  async deleteChannelOverwrite(serverKey: string, channelId: string, targetKind: OverwriteTarget, targetId: string): Promise<void> {
    this.enter('deleteChannelOverwrite', [serverKey, channelId, targetKind, targetId]);
    this.admin.deleteChannelOverwrite(serverKey, channelId, targetKind, targetId);
  }

  async createRole(
    serverKey: string,
    name: string,
    color: number,
    permissions: PermissionSet,
    hoist: boolean,
    mentionable: boolean,
    maxUploadBytes: number | undefined,
  ): Promise<RoleRecord> {
    this.enter('createRole', [serverKey, name, color, permissions, hoist, mentionable, maxUploadBytes]);
    return this.admin.createRole(serverKey, name, color, permissions, hoist, mentionable, maxUploadBytes);
  }

  async updateRole(serverKey: string, roleId: string, changes: RoleChangesRecord): Promise<void> {
    this.enter('updateRole', [serverKey, roleId, changes]);
    this.admin.updateRole(serverKey, roleId, changes);
  }

  async deleteRole(serverKey: string, roleId: string): Promise<void> {
    this.enter('deleteRole', [serverKey, roleId]);
    this.admin.deleteRole(serverKey, roleId);
  }

  async reorderRoles(serverKey: string, roleIds: string[]): Promise<void> {
    this.enter('reorderRoles', [serverKey, roleIds]);
    this.admin.reorderRoles(serverKey, roleIds);
  }

  async addMemberRole(serverKey: string, userId: string, roleId: string): Promise<void> {
    this.enter('addMemberRole', [serverKey, userId, roleId]);
    this.admin.addMemberRole(serverKey, userId, roleId);
  }

  async removeMemberRole(serverKey: string, userId: string, roleId: string): Promise<void> {
    this.enter('removeMemberRole', [serverKey, userId, roleId]);
    this.admin.removeMemberRole(serverKey, userId, roleId);
  }

  async kickMember(serverKey: string, userId: string, reason: string | undefined): Promise<void> {
    this.enter('kickMember', [serverKey, userId, reason]);
    this.admin.kickMember(serverKey, userId, reason);
  }

  async banMember(serverKey: string, userId: string, reason: string | undefined): Promise<void> {
    this.enter('banMember', [serverKey, userId, reason]);
    this.admin.banMember(serverKey, userId, reason);
  }

  async unbanMember(serverKey: string, userId: string): Promise<void> {
    this.enter('unbanMember', [serverKey, userId]);
    this.admin.unbanMember(serverKey, userId);
  }

  async fetchBans(serverKey: string): Promise<BanRecord[]> {
    this.enter('fetchBans', [serverKey]);
    return this.admin.fetchBans(serverKey);
  }

  async updateVoiceSettings(serverKey: string, changes: VoiceSettingsChangesRecord): Promise<void> {
    this.enter('updateVoiceSettings', [serverKey, changes]);
    this.admin.updateVoiceSettings(serverKey, changes);
  }

  async updateUploadSettings(serverKey: string, blockedExtensions: string[] | undefined): Promise<void> {
    this.enter('updateUploadSettings', [serverKey, blockedExtensions]);
    this.admin.updateUploadSettings(serverKey, blockedExtensions);
  }

  async updatePrivateSettings(serverKey: string, enabled: boolean | undefined, friendsOnly: boolean | undefined): Promise<void> {
    this.enter('updatePrivateSettings', [serverKey, enabled, friendsOnly]);
    this.admin.updatePrivateSettings(serverKey, enabled, friendsOnly);
  }

  async commandSettings(serverKey: string): Promise<CommandListRecord> {
    this.enter('commandSettings', [serverKey]);
    return this.admin.commandSettings(serverKey);
  }

  async updateCommandSettings(serverKey: string, changes: CommandSettingsChangesRecord): Promise<CommandListRecord> {
    this.enter('updateCommandSettings', [serverKey, changes]);
    return this.admin.updateCommandSettings(serverKey, changes);
  }

  async updateSoundboardSound(serverKey: string, soundId: string, changes: SoundboardSoundChangesRecord): Promise<SoundboardSoundRecord> {
    this.enter('updateSoundboardSound', [serverKey, soundId, changes]);
    return this.admin.updateSoundboardSound(serverKey, soundId, changes);
  }

  async deleteSoundboardSound(serverKey: string, soundId: string): Promise<void> {
    this.enter('deleteSoundboardSound', [serverKey, soundId]);
    this.admin.deleteSoundboardSound(serverKey, soundId);
  }

  async soundboardOpenDraft(path: string): Promise<SoundDraftRecord> {
    this.enter('soundboardOpenDraft', [path]);
    return this.admin.soundboardOpenDraft(path);
  }

  async soundboardPreviewDraft(selection: SoundSelectionRecord): Promise<void> {
    this.enter('soundboardPreviewDraft', [selection]);
    this.admin.soundboardPreviewDraft(selection);
  }

  async soundboardUpload(serverKey: string, selection: SoundSelectionRecord, name: string, emoji: string | undefined): Promise<SoundboardSoundRecord> {
    this.enter('soundboardUpload', [serverKey, selection, name, emoji]);
    return this.admin.soundboardUpload(serverKey, selection, name, emoji);
  }

  soundboardCloseDraft(draftId: number): void {
    this.enter('soundboardCloseDraft', [draftId]);
    this.admin.soundboardCloseDraft(draftId);
  }

  // Soundboard ------------------------------------------------------------

  private lastSound = new Map<string, number>();

  soundboardDefaultSounds(): DefaultSoundRecord[] {
    this.enter('soundboardDefaultSounds', []);
    return defaultSounds;
  }

  /** Played for everyone: this device's ring shows, as the server's effect would. */
  async soundboardPlay(serverKey: string, channelId: string, soundRef: string, external: ExternalSoundRecord | undefined): Promise<void> {
    this.enter('soundboardPlay', [serverKey, channelId, soundRef, external]);
    if (!this.voice || this.voiceServer !== serverKey || this.voice.channelId !== channelId) throw new MobileError.NotConnected();
    const now = this.now();
    const last = this.lastSound.get(serverKey);
    if (last !== undefined && now - last < 3_000) {
      throw new MobileError.Server({ code: 'sound_cooldown', message: 'wait for the cooldown', retryAfterMs: 3_000 - (now - last) });
    }
    this.lastSound.set(serverKey, now);
    const name = external?.sound.name ?? defaultSounds.find((sound) => `default:${sound.id}` === soundRef)?.name ?? 'Sound';
    this.emit(
      new MobileEvent.SoundPlayed({
        serverKey,
        effect: { channelId, userId: SELF_ID, soundRef, name, emoji: undefined, startedAtMs: now, durationMs: 1_500 },
      }),
    );
  }

  async soundboardPreview(serverKey: string, soundRef: string): Promise<void> {
    this.enter('soundboardPreview', [serverKey, soundRef]);
  }

  // Voice messages --------------------------------------------------------

  private recordingSince: number | null = null;
  private levelTimer: ReturnType<typeof setInterval> | null = null;
  private drafts = new Map<number, VoiceDraftRecord>();
  private nextDraft = 1;
  private playing: { item: PlaybackItemRecord; positionMs: number; durationMs: number } | null = null;

  voiceRecordStart(maxSeconds: number): void {
    this.enter('voiceRecordStart', [maxSeconds]);
    if (this.recordingSince !== null) throw new MobileError.InvalidInput({ message: 'already recording' });
    this.recordingSince = this.now();
    // A voice that rises and falls, as a live recording sends.
    if (this.live) {
      let step = 0;
      this.levelTimer = setInterval(() => {
        step += 1;
        this.emit(new MobileEvent.VoiceRecordLevel({ level: 0.15 + 0.6 * Math.abs(Math.sin(step / 5)) * Math.random() }));
      }, 33);
    }
  }

  /** A recording made in a test (whose clock stands still) lasts 2 s. */
  voiceRecordStop(): VoiceDraftRecord {
    this.enter('voiceRecordStop', []);
    if (this.recordingSince === null) throw new MobileError.InvalidInput({ message: 'not recording' });
    const durationMs = this.live ? this.now() - this.recordingSince : 2_000;
    this.endRecording();
    const draft: VoiceDraftRecord = { draftId: this.nextDraft++, durationMs, waveform: fakeWaveform(durationMs) };
    this.drafts.set(draft.draftId, draft);
    return draft;
  }

  voiceRecordCancel(): void {
    this.enter('voiceRecordCancel', []);
    this.endRecording();
  }

  private endRecording(): void {
    this.recordingSince = null;
    if (this.levelTimer) clearInterval(this.levelTimer);
    this.levelTimer = null;
  }

  voiceDraftDiscard(draftId: number): void {
    this.enter('voiceDraftDiscard', [draftId]);
    this.drafts.delete(draftId);
  }

  async voiceMessageSend(serverKey: string, channelId: string, nonce: string, draftId: number): Promise<MessageRecord> {
    this.enter('voiceMessageSend', [serverKey, channelId, nonce, draftId]);
    const draft = this.drafts.get(draftId);
    if (!draft) throw new MobileError.InvalidInput({ message: `voice draft ${draftId} not found` });
    this.drafts.delete(draftId);
    return this.post(serverKey, channelId, '', nonce, [
      {
        id: String(this.id()),
        filename: 'voice-message.ogg',
        contentType: 'audio/ogg',
        sizeBytes: Math.round(draft.durationMs * 4),
        kind: AttachmentKind.VoiceMessage,
        width: undefined,
        height: undefined,
        durationMs: draft.durationMs,
        waveform: draft.waveform,
        hasThumbnail: false,
        thumbnailWidth: undefined,
        thumbnailHeight: undefined,
        animated: false,
      },
    ]);
  }

  async voicePlay(item: PlaybackItemRecord, positionMs: number, speed: number): Promise<void> {
    this.enter('voicePlay', [item, positionMs, speed]);
    const durationMs = PlaybackItemRecord.Draft.instanceOf(item) ? (this.drafts.get(item.inner.draftId)?.durationMs ?? 0) : 4_000;
    this.playing = { item, positionMs, durationMs };
    this.emitPlayback(true);
  }

  voicePause(): void {
    this.enter('voicePause', []);
    this.emitPlayback(false);
  }

  voiceResume(): void {
    this.enter('voiceResume', []);
    this.emitPlayback(true);
  }

  voiceSeek(positionMs: number): void {
    this.enter('voiceSeek', [positionMs]);
    if (this.playing) this.playing.positionMs = positionMs;
    this.emitPlayback(true);
  }

  voiceSetSpeed(speed: number): void {
    this.enter('voiceSetSpeed', [speed]);
  }

  voiceStop(): void {
    this.enter('voiceStop', []);
    this.playing = null;
  }

  // Plugin views (plugins M4 Task 7): a view of any plugin channel or
  // activity plays the recorded tickets session (fixtures/tickets-*.json):
  // the opening batches at once, and an input equal to a recorded one in
  // kind, event and node brings the batches it brought.
  setPluginFeatures(features: string[]): void {
    this.enter('setPluginFeatures', [features]);
  }

  viewOutputsAttach(): bigint {
    this.enter('viewOutputsAttach', []);
    this.viewGeneration += 1n;
    // A wait under the older generation ends with an empty batch.
    const older = this.viewWaiter;
    this.viewWaiter = null;
    older?.([]);
    return this.viewGeneration;
  }

  nextViewOutputs(generation: bigint, max: number): Promise<ViewOutputRecord[]> {
    this.enter('nextViewOutputs', [generation, max]);
    if (generation !== this.viewGeneration) return Promise.resolve([]);
    if (this.viewQueue.length > 0) return Promise.resolve(this.viewQueue.splice(0, max));
    return new Promise((resolve) => {
      this.viewWaiter = (records) => resolve(records.length > 0 ? records.splice(0, max) : records);
    });
  }

  /** Batches as the core would send them (tests). */
  emitViewOutputs(...records: ViewOutputRecord[]): void {
    this.viewQueue.push(...records);
    const waiter = this.viewWaiter;
    if (waiter && this.viewQueue.length > 0) {
      this.viewWaiter = null;
      waiter(this.viewQueue.splice(0));
    }
  }

  /** The next viewOpen sends its batches but returns its id only when released (tests). */
  pauseViewOpen(): () => void {
    let release = () => {};
    this.viewOpenGate = new Promise<void>((resolve) => {
      release = resolve;
    });
    return release;
  }

  async viewOpen(serverKey: string, channelId: string, contextJson: string): Promise<string> {
    this.enter('viewOpen', [serverKey, channelId, contextJson]);
    return this.playView();
  }

  async viewOpenActivity(serverKey: string, sessionId: string, channelId: string, activityKey: string, contextJson: string): Promise<string> {
    this.enter('viewOpenActivity', [serverKey, sessionId, channelId, activityKey, contextJson]);
    return this.playView();
  }

  viewInput(viewId: string, json: string): void {
    this.enter('viewInput', [viewId, json]);
    if (!this.openViews.has(viewId)) return;
    const input = JSON.parse(json) as Record<string, unknown>;
    const step = ticketsSession.find(
      (recorded) =>
        recorded.input !== null &&
        recorded.input.kind === input.kind &&
        recorded.input.event === input.event &&
        recorded.input.node === input.node,
    );
    if (step) this.emitBatches(viewId, step.batches);
  }

  viewClose(viewId: string): void {
    this.enter('viewClose', [viewId]);
    this.openViews.delete(viewId);
  }

  async pluginAssetFile(serverKey: string, pluginId: string, path: string): Promise<string> {
    this.enter('pluginAssetFile', [serverKey, pluginId, path]);
    return FAKE_PLUGIN_IMAGE;
  }

  async pluginImageFile(serverKey: string, pluginId: string, sourceJson: string): Promise<string> {
    this.enter('pluginImageFile', [serverKey, pluginId, sourceJson]);
    return FAKE_PLUGIN_IMAGE;
  }

  async viewUpload(viewId: string, nodeId: bigint, path: string): Promise<void> {
    this.enter('viewUpload', [viewId, nodeId, path]);
  }

  /** Starts an activity in a call: the running one when it runs there; four at most. */
  async activityStart(serverKey: string, channelId: string, pluginId: string, activityKey: string): Promise<ActivitySessionRecord> {
    this.enter('activityStart', [serverKey, channelId, pluginId, activityKey]);
    const inCall = this.activities.filter((session) => session.channelId === channelId);
    const running = inCall.find((session) => session.pluginId === pluginId && session.activityKey === activityKey);
    if (running) return running;
    if (inCall.length >= 4) {
      throw new MobileError.Server({ code: 'plugin_limit', message: 'this call has as many activities as it can', retryAfterMs: undefined });
    }
    const registered = snapshot(serverKey).pluginActivities.find((entry) => entry.pluginId === pluginId && entry.activityKey === activityKey);
    if (!registered) {
      throw new MobileError.Server({ code: 'plugin_unavailable', message: 'that activity is not available', retryAfterMs: undefined });
    }
    const session: ActivitySessionRecord = {
      id: String(this.nextId++),
      channelId,
      pluginId,
      activityKey,
      name: registered.name,
      icon: registered.icon,
      pluginName: registered.pluginName,
      starterId: SELF_ID,
      startedAtMs: BigInt(this.now()),
      viewerIds: [],
    };
    this.activities.push(session);
    this.emit(new MobileEvent.ActivitySessionCreated({ serverKey, session }));
    return session;
  }

  async activityEnd(serverKey: string, sessionId: string): Promise<void> {
    this.enter('activityEnd', [serverKey, sessionId]);
    const session = this.activities.find((entry) => entry.id === sessionId);
    if (!session) return;
    this.activities = this.activities.filter((entry) => entry.id !== sessionId);
    this.emit(
      new MobileEvent.ActivitySessionDeleted({ serverKey, sessionId, channelId: session.channelId, reason: ActivityEndReason.Ended }),
    );
  }

  private async playView(): Promise<string> {
    const viewId = `fake-view-${++this.viewIds}`;
    this.openViews.add(viewId);
    // The core sends a view's first batches before view_open returns.
    this.emitBatches(viewId, ticketsOpened.batches);
    const gate = this.viewOpenGate;
    this.viewOpenGate = null;
    if (gate) await gate;
    return viewId;
  }

  private emitBatches(viewId: string, batches: unknown[]): void {
    this.emitViewOutputs(...batches.map((batch) => ({ viewId, json: JSON.stringify(batch) })));
  }

  private emitPlayback(playing: boolean): void {
    if (!this.playing) return;
    const { item, positionMs, durationMs } = this.playing;
    this.emit(new MobileEvent.Playback({ item, positionMs, durationMs, playing, buffering: false }));
  }

  private enter(method: keyof CoreApi, args: unknown[]): void {
    this.calls.push({ method, args });
    if (this.failures.has(method)) {
      const error = this.failures.get(method);
      this.failures.delete(method);
      throw error;
    }
  }
}

/** A voice's levels, 0–255, 128 of them: louder in the middle. */
function fakeWaveform(durationMs: number): number[] {
  return Array.from({ length: 128 }, (_, index) => Math.round(60 + 180 * Math.abs(Math.sin((index + durationMs / 100) / 6)) * (index % 7 === 0 ? 0.4 : 1)));
}
