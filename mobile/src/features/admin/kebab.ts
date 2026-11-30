// A text channel's name as the desktop writes it (`kebabName` in
// create_channel_dialog.dart, §4.11): lower case, dashes for spaces, only
// letters, digits, dashes and underscores. "Release Notes!" is "release-notes".
export function kebabName(name: string): string {
  return name
    .toLowerCase()
    .replace(/\s+/g, '-')
    .replace(/[^\p{L}\p{N}\-_]/gu, '')
    .replace(/-{2,}/g, '-');
}

/** What is sent for a text channel's name: kebab case without dashes at either end. */
export function cleanChannelName(name: string, textLike: boolean): string {
  const trimmed = name.trim();
  return textLike ? kebabName(trimmed).replace(/^-+|-+$/g, '') : trimmed;
}
