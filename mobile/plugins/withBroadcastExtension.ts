// Sharing the screen on iOS (phone P7, Task 13): Opencord's Broadcast Upload
// Extension, a target of its own in the generated Xcode project. ReplayKit
// gives the extension the screen; it encodes it itself and writes the
// pictures to the app over a Unix socket in the App Group's container
// (mobile/modules/video-view/ios/{Broadcast,Core}). The extension compiles
// those files where they are (paths from ios/), so the code stays in the
// module; this plugin writes only its Info.plist and entitlements.
//
// Both targets get the App Group; the app's Info.plist names the group and
// the extension (OpencordAppGroup, OpencordBroadcastExtension) for
// ScreenSender.swift. The App Group must be registered for the team's app
// ids on Apple's side before a signed build can use it.
import fs from 'node:fs';
import path from 'node:path';

import {
  type ConfigPlugin,
  type XcodeProject,
  withDangerousMod,
  withEntitlementsPlist,
  withInfoPlist,
  withXcodeProject,
} from 'expo/config-plugins';

export const TARGET = 'OpencordBroadcast';
/** The plan's group (phone P7, Task 13). */
export const DEFAULT_APP_GROUP = 'group.dev.opencord.opencord';
const APP_GROUPS = 'com.apple.security.application-groups';
const DEPLOYMENT_TARGET = '16.4';

/** What the extension compiles, from the Xcode project's folder (ios/). */
export const SOURCES = [
  '../modules/video-view/ios/Broadcast/SampleHandler.swift',
  '../modules/video-view/ios/LayerEncoder.swift',
  '../modules/video-view/ios/Core/CameraLayers.swift',
  '../modules/video-view/ios/Core/ScreenWire.swift',
  '../modules/video-view/ios/Core/ScreenSocket.swift',
];

export interface BroadcastOptions {
  appGroup?: string;
}

/** The extension's bundle id: the app's, as Apple requires, and a suffix. */
export function extensionBundleId(appBundleId: string): string {
  return `${appBundleId}.broadcast`;
}

/** [entitlements] with [group] in its App Groups, once. */
export function withAppGroupEntitlement(entitlements: Record<string, unknown>, group: string): Record<string, unknown> {
  const groups = Array.isArray(entitlements[APP_GROUPS]) ? (entitlements[APP_GROUPS] as string[]) : [];
  return { ...entitlements, [APP_GROUPS]: groups.includes(group) ? groups : [...groups, group] };
}

const escape = (text: string) => text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');

/** The extension's Info.plist: a broadcast upload extension in sample-buffer mode. */
export function extensionInfoPlist(appGroup: string, version: string, build: string): string {
  return `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>$(DEVELOPMENT_LANGUAGE)</string>
  <key>CFBundleDisplayName</key>
  <string>Opencord</string>
  <key>CFBundleExecutable</key>
  <string>$(EXECUTABLE_NAME)</string>
  <key>CFBundleIdentifier</key>
  <string>$(PRODUCT_BUNDLE_IDENTIFIER)</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>$(PRODUCT_NAME)</string>
  <key>CFBundlePackageType</key>
  <string>$(PRODUCT_BUNDLE_PACKAGE_TYPE)</string>
  <key>CFBundleShortVersionString</key>
  <string>${escape(version)}</string>
  <key>CFBundleVersion</key>
  <string>${escape(build)}</string>
  <key>NSExtension</key>
  <dict>
    <key>NSExtensionPointIdentifier</key>
    <string>com.apple.broadcast-services-upload</string>
    <key>NSExtensionPrincipalClass</key>
    <string>$(PRODUCT_MODULE_NAME).SampleHandler</string>
    <key>RPBroadcastProcessMode</key>
    <string>RPBroadcastProcessModeSampleBuffer</string>
  </dict>
  <key>OpencordAppGroup</key>
  <string>${escape(appGroup)}</string>
</dict>
</plist>
`;
}

export function extensionEntitlements(appGroup: string): string {
  return `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>${APP_GROUPS}</key>
  <array>
    <string>${escape(appGroup)}</string>
  </array>
</dict>
</plist>
`;
}

/** What the plugin reads and writes in a pbxproj's objects; xcode parses them loosely. */
interface Entry {
  value: string;
  comment?: string;
}
interface PbxObject {
  [key: string]: unknown;
}
interface NativeTarget extends PbxObject {
  name?: string;
  buildConfigurationList: string;
  buildPhases: Entry[];
  dependencies: Entry[];
}
type Section = Record<string, PbxObject | string>;
type Objects = Record<string, Section>;

const quoted = (value: string) => `"${value}"`;

function objects(project: XcodeProject): Objects {
  return project.hash.project.objects as Objects;
}

function section(project: XcodeProject, isa: string): Section {
  const all = objects(project);
  all[isa] ??= {};
  return all[isa];
}

/** The target named [name], or undefined. */
export function findTarget(project: XcodeProject, name: string): { uuid: string; target: NativeTarget } | undefined {
  const targets = section(project, 'PBXNativeTarget');
  for (const [uuid, target] of Object.entries(targets)) {
    if (uuid.endsWith('_comment') || typeof target !== 'object') continue;
    const native = target as NativeTarget;
    if (native.name === name || native.name === quoted(name)) return { uuid, target: native };
  }
  return undefined;
}

/** Each of [target]'s configurations' build settings (Debug, Release), to change in place. */
export function buildSettingsOf(project: XcodeProject, target: NativeTarget): Record<string, string>[] {
  const lists = section(project, 'XCConfigurationList');
  const configurations = section(project, 'XCBuildConfiguration');
  const list = lists[target.buildConfigurationList] as { buildConfigurations?: Entry[] } | undefined;
  return (list?.buildConfigurations ?? []).map(
    (entry) => (configurations[entry.value] as { buildSettings: Record<string, string> }).buildSettings,
  );
}

/**
 * Adds the extension's target to [project]: its build settings, its
 * sources from the module, its Info.plist and entitlements in a group of
 * its own, embedded in the app, which depends on it. Nothing when it is
 * there already (a second prebuild).
 */
export function addBroadcastTarget(project: XcodeProject, appBundleId: string): void {
  if (findTarget(project, TARGET)) return;
  // xcode adds the app's dependency on the extension only where these exist;
  // a fresh Expo project has none.
  section(project, 'PBXTargetDependency');
  section(project, 'PBXContainerItemProxy');
  section(project, 'PBXCopyFilesBuildPhase');

  const app = project.getFirstTarget();
  const appSettings = buildSettingsOf(project, app.firstTarget as NativeTarget)[0] ?? {};
  const target = project.addTarget(TARGET, 'app_extension', TARGET, extensionBundleId(appBundleId));
  // The embed phase goes right after the app's Frameworks, before its script
  // phases: embedding after "Bundle React Native code and images" makes
  // Xcode 15 and later see a cycle in the app's build.
  const appPhases = (app.firstTarget as NativeTarget).buildPhases;
  const embed = appPhases.findIndex((phase) => {
    const copy = section(project, 'PBXCopyFilesBuildPhase')[phase.value];
    return typeof copy === 'object' && copy.dstSubfolderSpec === 13;
  });
  if (embed >= 0) {
    const [phase] = appPhases.splice(embed, 1);
    const frameworks = appPhases.findIndex((entry) => typeof section(project, 'PBXFrameworksBuildPhase')[entry.value] === 'object');
    if (phase) appPhases.splice(frameworks >= 0 ? frameworks + 1 : 0, 0, phase);
  }

  for (const settings of buildSettingsOf(project, target.pbxNativeTarget as NativeTarget)) {
    Object.assign(settings, {
      INFOPLIST_FILE: quoted(`${TARGET}/Info.plist`),
      CODE_SIGN_ENTITLEMENTS: quoted(`${TARGET}/${TARGET}.entitlements`),
      PRODUCT_BUNDLE_IDENTIFIER: quoted(extensionBundleId(appBundleId)),
      PRODUCT_NAME: quoted('$(TARGET_NAME)'),
      SWIFT_VERSION: '5.0',
      IPHONEOS_DEPLOYMENT_TARGET: DEPLOYMENT_TARGET,
      TARGETED_DEVICE_FAMILY: quoted('1,2'),
      APPLICATION_EXTENSION_API_ONLY: 'YES',
      SKIP_INSTALL: 'YES',
      CLANG_ENABLE_MODULES: 'YES',
      GENERATE_INFOPLIST_FILE: 'NO',
      CODE_SIGN_STYLE: 'Automatic',
      SDKROOT: 'iphoneos',
    });
    const team = appSettings.DEVELOPMENT_TEAM;
    if (team) settings.DEVELOPMENT_TEAM = team;
  }

  // The extension's own files, in a group of its own under the project's.
  const group = project.addPbxGroup([`Info.plist`, `${TARGET}.entitlements`], TARGET, TARGET);
  const mainGroup = project.getFirstProject().firstProject.mainGroup;
  project.addToPbxGroup(group.uuid, mainGroup);
  // addPbxGroup makes build files for them too, in no phase: the plist and
  // the entitlements are build settings' files, never resources.
  const grouped = new Set((group.pbxGroup.children as Entry[]).map((child) => child.value));
  const built = section(project, 'PBXBuildFile');
  for (const [key, file] of Object.entries(built)) {
    if (typeof file === 'object' && grouped.has(file.fileRef as string)) {
      delete built[key];
      delete built[`${key}_comment`];
    }
  }

  // The sources stay in the module: referenced from the project's folder.
  const files = section(project, 'PBXFileReference');
  const buildFiles = section(project, 'PBXBuildFile');
  const phase = project.addBuildPhase([], 'PBXSourcesBuildPhase', 'Sources', target.uuid).buildPhase as { files: Entry[] };
  for (const source of SOURCES) {
    const name = path.posix.basename(source);
    const fileRef = project.generateUuid();
    files[fileRef] = {
      isa: 'PBXFileReference',
      lastKnownFileType: 'sourcecode.swift',
      name: quoted(name),
      path: quoted(source),
      sourceTree: 'SOURCE_ROOT',
    };
    files[`${fileRef}_comment`] = name;
    project.addToPbxGroup({ fileRef, basename: name } as unknown as string, group.uuid);
    const buildFile = project.generateUuid();
    buildFiles[buildFile] = { isa: 'PBXBuildFile', fileRef, fileRef_comment: name };
    buildFiles[`${buildFile}_comment`] = `${name} in Sources`;
    phase.files.push({ value: buildFile, comment: `${name} in Sources` });
  }
  project.addBuildPhase([], 'PBXFrameworksBuildPhase', 'Frameworks', target.uuid);
  project.addBuildPhase([], 'PBXResourcesBuildPhase', 'Resources', target.uuid);
}

export const withBroadcastExtension: ConfigPlugin<BroadcastOptions | void> = (config, options) => {
  const appGroup = options?.appGroup ?? DEFAULT_APP_GROUP;
  const bundleId = config.ios?.bundleIdentifier;
  if (!bundleId) throw new Error('plugins/withBroadcastExtension.ts needs ios.bundleIdentifier');

  config = withEntitlementsPlist(config, (mod) => {
    mod.modResults = withAppGroupEntitlement(mod.modResults, appGroup) as typeof mod.modResults;
    return mod;
  });
  config = withInfoPlist(config, (mod) => {
    mod.modResults.OpencordAppGroup = appGroup;
    mod.modResults.OpencordBroadcastExtension = extensionBundleId(bundleId);
    return mod;
  });
  config = withDangerousMod(config, [
    'ios',
    (mod) => {
      const folder = path.join(mod.modRequest.platformProjectRoot, TARGET);
      fs.mkdirSync(folder, { recursive: true });
      const version = mod.version ?? '0.0.1';
      const build = mod.ios?.buildNumber ?? '1';
      fs.writeFileSync(path.join(folder, 'Info.plist'), extensionInfoPlist(appGroup, version, build));
      fs.writeFileSync(path.join(folder, `${TARGET}.entitlements`), extensionEntitlements(appGroup));
      return mod;
    },
  ]);
  return withXcodeProject(config, (mod) => {
    addBroadcastTarget(mod.modResults, bundleId);
    return mod;
  });
};
