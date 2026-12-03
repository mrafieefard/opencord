import fs from 'node:fs';
import path from 'node:path';

import xcode from 'xcode';

import {
  addBroadcastTarget,
  buildSettingsOf,
  extensionEntitlements,
  extensionInfoPlist,
  findTarget,
  SOURCES,
  TARGET,
  withAppGroupEntitlement,
} from '../withBroadcastExtension';

// An Expo-shaped app project (one target), as `expo prebuild` writes it.
function project() {
  const parsed = xcode.project(path.join(__dirname, 'fixtures', 'app.pbxproj'));
  parsed.parseSync();
  return parsed;
}

function found(parsed: ReturnType<typeof project>) {
  const target = findTarget(parsed, TARGET);
  if (!target) throw new Error('no extension target');
  return target;
}

describe('withBroadcastExtension', () => {
  // Fails if a second prebuild adds a second extension target, or the
  // extension isn't an app extension embedded in the app that depends on it
  // (Xcode would build the app without it, and the picker would offer
  // nothing).
  it('adds one embedded broadcast extension that the app depends on, when applied twice', () => {
    const parsed = project();
    addBroadcastTarget(parsed, 'dev.opencord.mobile');
    addBroadcastTarget(parsed, 'dev.opencord.mobile');
    const objects = parsed.hash.project.objects;

    const targets = Object.entries(objects.PBXNativeTarget).filter(([key]) => !key.endsWith('_comment'));
    expect(targets).toHaveLength(2);
    const extension = found(parsed);
    expect(extension.target.productType).toBe('"com.apple.product-type.app-extension"');

    const app = parsed.getFirstTarget().firstTarget;
    const dependencies = app.dependencies.map((entry: { value: string }) => objects.PBXTargetDependency[entry.value].target);
    expect(dependencies).toEqual([extension.uuid]);

    // Embedded: the app copies the .appex into its PlugIns (13).
    const copies = Object.entries(objects.PBXCopyFilesBuildPhase)
      .filter(([key]) => !key.endsWith('_comment'))
      .map(([, phase]) => phase as { dstSubfolderSpec: number; files: unknown[] });
    expect(copies).toHaveLength(1);
    expect(copies[0]?.dstSubfolderSpec).toBe(13);
    expect(copies[0]?.files).toHaveLength(1);
    const appPhases = app.buildPhases.map((entry: { value: string }) => entry.value);
    // Right after the app's Frameworks, before any script phase (an embed
    // after them makes Xcode 15 see a cycle).
    const embed = Object.keys(objects.PBXCopyFilesBuildPhase).find((key) => !key.endsWith('_comment'));
    expect(appPhases).toEqual(['13B07F871A680F5B00A75B9A', '13B07F8C1A680F5B00A75B9A', embed, '00DD1BFF1BD5951E006B06BC']);
  });

  // Fails if the extension's bundle id doesn't start with the app's (Apple
  // refuses it), it is signed without the App Group, or builds against APIs
  // an extension may not use.
  it('gives the extension the app-prefixed id, its plist, entitlements and the app team', () => {
    const parsed = project();
    addBroadcastTarget(parsed, 'dev.opencord.mobile');
    const extension = found(parsed);

    for (const settings of buildSettingsOf(parsed, extension.target)) {
      expect(settings.PRODUCT_BUNDLE_IDENTIFIER).toBe('"dev.opencord.mobile.broadcast"');
      expect(settings.INFOPLIST_FILE).toBe('"OpencordBroadcast/Info.plist"');
      expect(settings.CODE_SIGN_ENTITLEMENTS).toBe('"OpencordBroadcast/OpencordBroadcast.entitlements"');
      expect(settings.APPLICATION_EXTENSION_API_ONLY).toBe('YES');
      expect(settings.IPHONEOS_DEPLOYMENT_TARGET).toBe('16.4');
      expect(settings.DEVELOPMENT_TEAM).toBe('ABCDE12345');
    }
  });

  // Fails if the extension doesn't compile the module's files where they
  // are (a copy would drift from the app's), or compiles one twice.
  it("compiles the module's broadcast, encoder and wire files from where they are", () => {
    const parsed = project();
    addBroadcastTarget(parsed, 'dev.opencord.mobile');
    const objects = parsed.hash.project.objects;
    const extension = found(parsed);

    const sources = extension.target.buildPhases
      .map((entry: { value: string }) => objects.PBXSourcesBuildPhase?.[entry.value])
      .find(Boolean);
    const paths = sources.files.map((entry: { value: string }) => {
      const fileRef = objects.PBXBuildFile[entry.value].fileRef;
      const file = objects.PBXFileReference[fileRef];
      expect(file.sourceTree).toBe('SOURCE_ROOT');
      return file.path.replace(/"/g, '');
    });
    expect(paths).toEqual(SOURCES);
    // The plist and entitlements are settings' files: no build file at all.
    const builtNames = Object.keys(objects.PBXBuildFile)
      .filter((key) => key.endsWith('_comment'))
      .map((key) => objects.PBXBuildFile[key]);
    expect(builtNames.filter((name: string) => /Info\.plist|entitlements/.test(name))).toEqual([]);
    // From ios/, the module is a folder up: mobile/modules/video-view/ios.
    for (const source of SOURCES) {
      expect(fs.existsSync(path.join(__dirname, '..', '..', 'ios', source))).toBe(true);
    }
  });

  // Fails if the extension isn't a sample-buffer broadcast upload extension
  // (the picker wouldn't list it), or can't find the app's group.
  it("writes a sample-buffer broadcast extension's plist and the group's entitlement", () => {
    const plist = extensionInfoPlist('group.dev.opencord.opencord', '0.0.3', '7');
    expect(plist).toContain('<string>com.apple.broadcast-services-upload</string>');
    expect(plist).toContain('<string>RPBroadcastProcessModeSampleBuffer</string>');
    expect(plist).toContain('<string>$(PRODUCT_MODULE_NAME).SampleHandler</string>');
    expect(plist).toContain('<key>OpencordAppGroup</key>\n  <string>group.dev.opencord.opencord</string>');
    expect(plist).toContain('<key>CFBundleShortVersionString</key>\n  <string>0.0.3</string>');
    expect(extensionEntitlements('group.dev.opencord.opencord')).toContain('<string>group.dev.opencord.opencord</string>');
  });

  // Fails if the app's own entitlements lose what they had, or get the
  // group twice on a second prebuild.
  it("adds the group to the app's entitlements once, keeping the rest", () => {
    const once = withAppGroupEntitlement({ 'aps-environment': 'development' }, 'group.a');
    const twice = withAppGroupEntitlement(once, 'group.a');
    expect(twice).toEqual({ 'aps-environment': 'development', 'com.apple.security.application-groups': ['group.a'] });
  });
});
