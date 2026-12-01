// The plugin-management calls of the fake core (phone P6): two installed
// plugins (Tickets, running, signed and verified, with every config kind;
// Board, crashed, unsigned), a package path that becomes a pending review,
// and a log a test can write to. Like FakeAdmin it doesn't check who may do
// what (P0's gates hide the rows; `failNext` drives a refusal).
import {
  ChannelKind,
  GithubCheck,
  MobileError,
  MobileEvent,
  PluginChannelState,
  PluginConfigKind,
  PluginLogLevel,
  PluginSignature,
  PluginState,
  type ChannelRecord,
  type PluginConfigValueRecord,
  type PluginLogLineRecord,
  type PluginRecord,
  type PluginReviewRecord,
} from '@opencord/core-native';


export const TICKETS = '7001';
export const BOARD = '7002';
const DICE = '7003';

/** A package path containing this is over the fake server's limit. */
export const BIG_PACKAGE = 'big';
const LIMIT_MB = 50;

function tickets(now: number): PluginRecord {
  return {
    id: TICKETS,
    name: 'Tickets',
    version: '1.2.0',
    author: 'Ava',
    description: 'Help-desk tickets in a channel.',
    github: 'github.com/ava/tickets',
    license: 'MIT',
    signature: PluginSignature.Signed,
    keyFingerprint: 'AB12 CD34 EF56',
    githubCheck: GithubCheck.Verified,
    state: PluginState.Running,
    statusReason: '',
    permissions: [
      { name: 'messages.send', granted: true, grantable: true },
      { name: 'channels.manage', granted: false, grantable: true },
    ],
    domains: ['api.example.com'],
    configFields: [
      { key: 'title', label: 'Title', kind: PluginConfigKind.Text, choices: [], required: true },
      { key: 'token', label: 'API token', kind: PluginConfigKind.Secret, choices: [], required: true },
      { key: 'limit', label: 'Open limit', kind: PluginConfigKind.Number, choices: [], required: false },
      { key: 'notify', label: 'Notify', kind: PluginConfigKind.Boolean, choices: [], required: false },
      { key: 'mode', label: 'Mode', kind: PluginConfigKind.Choice, choices: ['strict', 'relaxed'], required: false },
      { key: 'staff', label: 'Staff role', kind: PluginConfigKind.Role, choices: [], required: false },
      { key: 'room', label: 'Ticket channel', kind: PluginConfigKind.Channel, choices: [], required: false },
      { key: 'owner', label: 'Owner', kind: PluginConfigKind.User, choices: [], required: false },
    ],
    config: [
      { key: 'title', value: 'Help desk', hasValue: true },
      // A Secret comes back empty, with hasValue set.
      { key: 'token', value: '', hasValue: true },
    ],
    userId: '8001',
    roleId: '8101',
    installedAtMs: now - 86_400_000 * 3,
    updatedAtMs: now - 86_400_000,
    cpuPermille: 12,
    memoryBytes: 24_000_000,
    databaseBytes: 120_000,
    filesBytes: 0,
  };
}

function board(now: number): PluginRecord {
  return {
    ...tickets(now),
    id: BOARD,
    name: 'Board',
    version: '0.3.1',
    author: 'Kai',
    description: 'A notice board.',
    github: '',
    license: '',
    signature: PluginSignature.Unsigned,
    keyFingerprint: '',
    githubCheck: GithubCheck.Unspecified,
    state: PluginState.Crashed,
    statusReason: 'exited with code 1',
    permissions: [],
    domains: [],
    configFields: [],
    config: [],
    userId: '8002',
    roleId: '8102',
  };
}

function dice(now: number, mismatch: boolean): PluginRecord {
  return {
    ...board(now),
    id: DICE,
    name: 'Dice',
    version: '1.0.0',
    author: 'Mo',
    license: 'GPL-3.0',
    github: mismatch ? 'github.com/mo/dice' : '',
    githubCheck: mismatch ? GithubCheck.Mismatch : GithubCheck.Unspecified,
    state: PluginState.Stopped,
    statusReason: '',
    permissions: [{ name: 'messages.send', granted: false, grantable: true }],
  };
}

interface ServerPlugins {
  plugins: PluginRecord[];
  reviews: PluginReviewRecord[];
  /** What a Secret really holds; the records say only that it has a value. */
  secrets: Map<string, string>;
  logs: Map<string, PluginLogLineRecord[]>;
}

export class FakePlugins {
  private servers = new Map<string, ServerPlugins>();
  /** The plugins whose log a page is watching: `serverKey/pluginId`. */
  readonly watching = new Set<string>();
  /** Reviews the phone discarded, for a test. */
  readonly discarded: string[] = [];
  private seq = 0;
  private reviewIds = 0;

  constructor(
    private readonly emit: (...events: MobileEvent[]) => void,
    private readonly newId: () => number,
    private readonly now: () => number,
  ) {}

  private state(serverKey: string): ServerPlugins {
    let state = this.servers.get(serverKey);
    if (!state) {
      const now = this.now();
      state = {
        plugins: [tickets(now), board(now)],
        reviews: [],
        secrets: new Map([[`${TICKETS}/token`, 'sk-live-123']]),
        logs: new Map(),
      };
      this.servers.set(serverKey, state);
    }
    return state;
  }

  private find(serverKey: string, pluginId: string): PluginRecord {
    const plugin = this.state(serverKey).plugins.find((entry) => entry.id === pluginId);
    if (!plugin) throw new MobileError.Server({ code: 'not_found', message: 'plugin not found', retryAfterMs: undefined });
    return plugin;
  }

  private put(serverKey: string, plugin: PluginRecord): PluginRecord {
    const state = this.state(serverKey);
    state.plugins = state.plugins.some((entry) => entry.id === plugin.id)
      ? state.plugins.map((entry) => (entry.id === plugin.id ? plugin : entry))
      : [...state.plugins, plugin];
    this.emit(new MobileEvent.PluginUpserted({ serverKey, plugin }));
    return plugin;
  }

  /** A secret's real value, for a test. */
  secret(serverKey: string, pluginId: string, key: string): string | undefined {
    return this.state(serverKey).secrets.get(`${pluginId}/${key}`);
  }

  async fetchPlugins(serverKey: string): Promise<PluginRecord[]> {
    return this.state(serverKey).plugins;
  }

  async fetchPluginReviews(serverKey: string): Promise<PluginReviewRecord[]> {
    return this.state(serverKey).reviews;
  }

  async uploadPluginPackageFile(serverKey: string, path: string): Promise<PluginReviewRecord> {
    if (path.includes(BIG_PACKAGE)) {
      throw new MobileError.InvalidInput({ message: `This package is over the server's limit of ${LIMIT_MB} MB.` });
    }
    const state = this.state(serverKey);
    const mismatch = path.includes('mismatch');
    const update = path.includes('update');
    // Tickets, newer: a package carries no values, so its config is empty and the installed one's holds them.
    const ticketsUpdate = path.includes('tickets-update');
    const review: PluginReviewRecord = {
      reviewId: `review-${(this.reviewIds += 1)}`,
      plugin: ticketsUpdate ? { ...tickets(this.now()), version: '1.3.0', config: [] } : update ? { ...board(this.now()), version: '0.4.0' } : dice(this.now(), mismatch),
      installed: ticketsUpdate ? tickets(this.now()) : update ? board(this.now()) : undefined,
      newPermissions: update ? [] : ['messages.send'],
      licenseNeedsAcceptance: !update,
      expiresAtMs: this.now() + 600_000,
      dev: false,
    };
    state.reviews = [...state.reviews, review];
    this.emit(new MobileEvent.PluginReviewUpserted({ serverKey, review }));
    return review;
  }

  async confirmPluginReview(
    serverKey: string,
    reviewId: string,
    granted: string[],
    config: PluginConfigValueRecord[],
    acceptLicense: boolean,
  ): Promise<PluginRecord> {
    const state = this.state(serverKey);
    const review = state.reviews.find((entry) => entry.reviewId === reviewId);
    if (!review) throw new MobileError.Server({ code: 'not_found', message: 'review not found', retryAfterMs: undefined });
    if (review.licenseNeedsAcceptance && !acceptLicense) {
      throw new MobileError.Server({ code: 'invalid_request', message: 'the licence must be accepted', retryAfterMs: undefined });
    }
    state.reviews = state.reviews.filter((entry) => entry.reviewId !== reviewId);
    this.emit(new MobileEvent.PluginReviewRemoved({ serverKey, reviewId }));
    const installed: PluginRecord = {
      ...review.plugin,
      state: PluginState.Running,
      permissions: review.plugin.permissions.map((permission) => ({ ...permission, granted: granted.includes(permission.name) })),
      config: this.storeConfig(state, review.plugin.id, [], config),
    };
    return this.put(serverKey, installed);
  }

  async discardPluginReview(serverKey: string, reviewId: string): Promise<void> {
    this.discarded.push(reviewId);
    const state = this.state(serverKey);
    state.reviews = state.reviews.filter((entry) => entry.reviewId !== reviewId);
    this.emit(new MobileEvent.PluginReviewRemoved({ serverKey, reviewId }));
  }

  async setPluginPermissions(serverKey: string, pluginId: string, granted: string[]): Promise<PluginRecord> {
    const plugin = this.find(serverKey, pluginId);
    return this.put(serverKey, {
      ...plugin,
      permissions: plugin.permissions.map((permission) => ({ ...permission, granted: granted.includes(permission.name) })),
    });
  }

  /** Keeps a Secret sent as "" as it was; the record never holds a secret's text. */
  private storeConfig(state: ServerPlugins, pluginId: string, current: PluginConfigValueRecord[], sent: PluginConfigValueRecord[]): PluginConfigValueRecord[] {
    const next = new Map(current.map((value) => [value.key, value]));
    for (const value of sent) {
      const secretKey = `${pluginId}/${value.key}`;
      const known = state.secrets.has(secretKey);
      const isSecret = known || value.key.toLowerCase().includes('token') || value.key.toLowerCase().includes('secret');
      if (isSecret) {
        if (value.value !== '') state.secrets.set(secretKey, value.value);
        next.set(value.key, { key: value.key, value: '', hasValue: state.secrets.has(secretKey) });
      } else {
        next.set(value.key, { key: value.key, value: value.value, hasValue: value.hasValue });
      }
    }
    return [...next.values()];
  }

  async setPluginConfig(serverKey: string, pluginId: string, config: PluginConfigValueRecord[]): Promise<PluginRecord> {
    const plugin = this.find(serverKey, pluginId);
    return this.put(serverKey, { ...plugin, config: this.storeConfig(this.state(serverKey), pluginId, plugin.config, config) });
  }

  async setPluginRunning(serverKey: string, pluginId: string, running: boolean): Promise<PluginRecord> {
    const plugin = this.find(serverKey, pluginId);
    return this.put(serverKey, { ...plugin, state: running ? PluginState.Running : PluginState.Stopped, statusReason: '' });
  }

  async restartPlugin(serverKey: string, pluginId: string): Promise<PluginRecord> {
    const plugin = this.find(serverKey, pluginId);
    return this.put(serverKey, { ...plugin, state: PluginState.Running, statusReason: '' });
  }

  async uninstallPlugin(serverKey: string, pluginId: string, deleteData: boolean): Promise<void> {
    this.find(serverKey, pluginId);
    const state = this.state(serverKey);
    state.plugins = state.plugins.filter((entry) => entry.id !== pluginId);
    if (deleteData) for (const key of [...state.secrets.keys()]) if (key.startsWith(`${pluginId}/`)) state.secrets.delete(key);
    this.emit(new MobileEvent.PluginRemoved({ serverKey, pluginId }));
  }

  /** `count` older lines, oldest first, before the line `before`. */
  async fetchPluginLog(serverKey: string, pluginId: string, before: number | undefined, limit: number): Promise<PluginLogLineRecord[]> {
    const lines = this.state(serverKey).logs.get(pluginId) ?? [];
    const older = before === undefined ? lines : lines.filter((line) => line.seq < before);
    return older.slice(-limit);
  }

  async watchPluginLog(serverKey: string, pluginId: string, watch: boolean): Promise<void> {
    const key = `${serverKey}/${pluginId}`;
    if (watch) this.watching.add(key);
    else this.watching.delete(key);
  }

  /** The plugin writes lines; they are kept, and sent if a page is watching. */
  writeLog(serverKey: string, pluginId: string, texts: string[], level: PluginLogLevel = PluginLogLevel.Info): PluginLogLineRecord[] {
    const state = this.state(serverKey);
    const lines = texts.map((text) => ({ seq: (this.seq += 1), atMs: this.now(), level, text }));
    state.logs.set(pluginId, [...(state.logs.get(pluginId) ?? []), ...lines]);
    if (this.watching.has(`${serverKey}/${pluginId}`)) this.emit(new MobileEvent.PluginLogAppended({ serverKey, pluginId, lines }));
    return lines;
  }

  /** Crashes a plugin, as the core reports it. */
  crash(serverKey: string, pluginId: string): void {
    const plugin = this.find(serverKey, pluginId);
    this.put(serverKey, { ...plugin, state: PluginState.Crashed, statusReason: 'exited with code 1' });
  }

  /** Crashes a plugin the way the core announces it: described for nobody, so nothing is grantable. */
  crashAnnounced(serverKey: string, pluginId: string): void {
    const plugin = this.find(serverKey, pluginId);
    this.put(serverKey, {
      ...plugin,
      state: PluginState.Crashed,
      statusReason: 'exited with code 1',
      permissions: plugin.permissions.map((permission) => ({ ...permission, grantable: false })),
    });
  }

  async createPluginChannel(
    _serverKey: string,
    pluginId: string,
    typeKey: string,
    name: string,
    topic: string | undefined,
    parentId: string | undefined,
  ): Promise<ChannelRecord> {
    return {
      id: String(this.newId()),
      kind: ChannelKind.Plugin,
      name,
      topic: topic ?? '',
      parentId,
      position: 99,
      userLimit: 0,
      textInVoice: false,
      plugin: { pluginId, typeKey, state: PluginChannelState.Available },
      overwrites: [],
      bitrate: 64_000,
    };
  }
}

