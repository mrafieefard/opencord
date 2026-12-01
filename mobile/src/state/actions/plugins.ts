// Activities on this device (plugins M4 Task 8): starting one in this
// device's call and ending one for everyone. A refusal shows the desktop's
// words as a toast. Below them, managing a server's plugins (phone P6).
import {
  MobileError,
  MobileError_Tags,
  type ActivitySessionRecord,
  type PluginConfigValueRecord,
  type PluginRecord,
  type PluginReviewRecord,
} from '@opencord/core-native';
import * as DocumentPicker from 'expo-document-picker';
import { File } from 'expo-file-system';

import { describeError, getCore, refusalSentence } from '@/core';
import { errorKind } from '@/core/errors';
import { fileUri, filePath } from '@/core/paths';

import { loaded, removePlugin, upsertPlugin, upsertReview } from '../pluginsAdmin';
import { useAppStore } from '../store';
import { toast } from './ui';

/** The most activities one call holds (the server's limit). */
export const ACTIVITY_SESSIONS_PER_CALL = 4;

function serverCode(error: unknown): string | null {
  return MobileError.instanceOf(error) && error.tag === MobileError_Tags.Server ? error.inner.code : null;
}

/** Starts an activity in the call; the running session when it runs already. Null when refused. */
export async function startActivity(
  serverKey: string,
  channelId: string,
  pluginId: string,
  activityKey: string,
): Promise<ActivitySessionRecord | null> {
  try {
    return await getCore().activityStart(serverKey, channelId, pluginId, activityKey);
  } catch (error: unknown) {
    const code = serverCode(error);
    toast(
      code === 'plugin_unavailable'
        ? "This activity isn't available right now."
        : code === 'plugin_limit'
          ? `This call already has ${ACTIVITY_SESSIONS_PER_CALL} activities.`
          : code === 'forbidden'
            ? "You don't have permission to start activities here."
            : describeError(error),
      'error',
    );
    return null;
  }
}

/** Ends an activity for everyone in its call. */
export async function endActivity(serverKey: string, sessionId: string): Promise<void> {
  try {
    await getCore().activityEnd(serverKey, sessionId);
  } catch (error: unknown) {
    toast(describeError(error), 'error');
  }
}

/** Opens an activity on this device (Task 15 draws it); another open one closes. */
export function openActivity(serverKey: string, channelId: string, sessionId: string): void {
  useAppStore.setState({ openActivity: { serverKey, channelId, sessionId } });
}

// Managing a server's plugins (phone P6): the list and the install review.
// The desktop's Plugins page (plugins_page.dart, review_dialog.dart).

/** Fetches the installed plugins and the pending reviews into the store; throws when either fails. */
export async function loadPlugins(serverKey: string): Promise<void> {
  const core = getCore();
  const [plugins, reviews] = await Promise.all([core.fetchPlugins(serverKey), core.fetchPluginReviews(serverKey)]);
  useAppStore.setState((state) => ({ pluginsAdmin: { ...state.pluginsAdmin, [serverKey]: loaded(plugins, reviews) } }));
}

/** A package from Files, any type (the server says what isn't one); its path, or null when cancelled. */
export async function pickPackage(): Promise<string | null> {
  const result = await DocumentPicker.getDocumentAsync({ type: '*/*', copyToCacheDirectory: true, multiple: false });
  const asset = result.canceled ? undefined : result.assets?.[0];
  return asset ? filePath(asset.uri) : null;
}

// Reviews on the server belong to nobody: any admin sees every one. Only a
// review this app uploaded in this run is thrown away when its page closes;
// one it merely opened (another admin's on the desktop, a dev push, one left
// by a killed run) is left for its owner to finish or for the server to expire.
const uploadedHere = new Set<string>();

export function ownsReview(serverKey: string, reviewId: string): boolean {
  return uploadedHere.has(`${serverKey}/${reviewId}`);
}

/** For tests: forget which reviews this run uploaded. */
export function forgetOwnReviews(): void {
  uploadedHere.clear();
}

export type UploadResult = { review: PluginReviewRecord } | { error: string };

/**
 * Sends a picked package to the server for review. The facade reads the
 * file from its path, and refuses one over the server's limit before
 * reading it; a refusal comes back in its own words (or the server's).
 */
export async function uploadPackage(serverKey: string, path: string): Promise<UploadResult> {
  try {
    const review = await getCore().uploadPluginPackageFile(serverKey, path);
    uploadedHere.add(`${serverKey}/${review.reviewId}`);
    useAppStore.setState((state) => ({ pluginsAdmin: { ...state.pluginsAdmin, [serverKey]: upsertReview(state.pluginsAdmin[serverKey], review) } }));
    return { review };
  } catch (error: unknown) {
    console.warn(`upload plugin package failed: ${errorKind(error)}`);
    return { error: refusalSentence(error) };
  } finally {
    deleteCopy(path);
  }
}

/** The picker copied the package into the cache; once it is sent (or refused) nothing needs the copy. */
function deleteCopy(path: string): void {
  try {
    new File(fileUri(path)).delete();
  } catch {
    // Already gone, or not a file this app may remove.
  }
}

/** Installs (or updates) what a review holds, with the permissions and settings given. */
export async function confirmReview(
  serverKey: string,
  reviewId: string,
  granted: string[],
  config: PluginConfigValueRecord[],
  acceptLicense: boolean,
): Promise<PluginRecord> {
  return getCore().confirmPluginReview(serverKey, reviewId, granted, config, acceptLicense);
}

/**
 * Throws a review away on the server, as the desktop's Cancel and close do.
 * Never fails: a review the server already let go (expired) is gone anyway.
 */
export async function discardReview(serverKey: string, reviewId: string): Promise<void> {
  try {
    await getCore().discardPluginReview(serverKey, reviewId);
  } catch (error: unknown) {
    console.warn(`discard plugin review failed: ${errorKind(error)}`);
  }
}

// A plugin's page (phone P6): each call answers with the plugin as the core
// now has it, which goes into the store at once (the core's event says the
// same a moment later).

function keep(serverKey: string, plugin: PluginRecord): PluginRecord {
  useAppStore.setState((state) => ({ pluginsAdmin: { ...state.pluginsAdmin, [serverKey]: upsertPlugin(state.pluginsAdmin[serverKey], plugin) } }));
  return plugin;
}

/** Grants exactly [granted] of the plugin's permissions. */
export async function grantPermissions(serverKey: string, pluginId: string, granted: string[]): Promise<void> {
  keep(serverKey, await getCore().setPluginPermissions(serverKey, pluginId, granted));
}

export async function runPlugin(serverKey: string, pluginId: string, running: boolean): Promise<void> {
  keep(serverKey, await getCore().setPluginRunning(serverKey, pluginId, running));
}

export async function restartPluginNow(serverKey: string, pluginId: string): Promise<void> {
  keep(serverKey, await getCore().restartPlugin(serverKey, pluginId));
}

export async function uninstallPluginNow(serverKey: string, pluginId: string, deleteData: boolean): Promise<void> {
  await getCore().uninstallPlugin(serverKey, pluginId, deleteData);
  useAppStore.setState((state) => ({ pluginsAdmin: { ...state.pluginsAdmin, [serverKey]: removePlugin(state.pluginsAdmin[serverKey], pluginId) } }));
}

/** Saves the changed settings; answers with the plugin as the core now has it. A Secret's text never comes back. */
export async function saveConfig(serverKey: string, pluginId: string, config: PluginConfigValueRecord[]): Promise<PluginRecord> {
  return keep(serverKey, await getCore().setPluginConfig(serverKey, pluginId, config));
}
