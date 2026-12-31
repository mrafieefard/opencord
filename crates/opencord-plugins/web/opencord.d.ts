// Types for `window.opencord`, the page's link to its plugin's server script.
// Opencord defines it before the page's own scripts run. Everything else a
// page uses is the standard web platform.

interface Opencord {
  /**
   * Sends an event to the plugin's server script (`ui.on(name, ...)` there).
   * `data` is anything JSON can hold.
   */
  send(name: string, data?: unknown): void;

  /**
   * Listens for events the server script sends with `view:send(name, data)`
   * or `ui.send_*`. Returns a function that stops listening.
   */
  on(name: string, fn: (data: any) => void): () => void;

  /**
   * Uploads a file to the server for the plugin (its server script hears
   * `file_uploaded`). Resolves with the stored file's name and size. One
   * upload at a time.
   */
  upload(file: Blob, name?: string): Promise<{ name: string; size: number }>;

  /**
   * The text on the clipboard, only within a second of a click or key press
   * in the page, and only after the person chooses Allow in the dialog
   * Opencord shows. `null` when refused, without a press, or when the
   * clipboard holds no text.
   */
  readClipboard(): Promise<string | null>;
}

declare const opencord: Readonly<Opencord>;

interface Window {
  readonly opencord: Readonly<Opencord>;
}
