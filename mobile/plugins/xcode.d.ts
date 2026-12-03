// The `xcode` package Expo's config plugins use, as far as the plugin tests
// need it: it has no types of its own.
declare module 'xcode' {
  import type { XcodeProject } from 'expo/config-plugins';

  export function project(path: string): XcodeProject;
}
