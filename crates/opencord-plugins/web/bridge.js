// Opencord's bridge for a plugin's web app (web apps design §8). The core
// puts it first on every page, called with the app's start settings:
// `{"theme": {"mode", "vars"}, "fileInputs": "engine" | "bridge",
// "restoreSession"?: true}`. It
// defines `window.opencord` (send, on, upload, readClipboard) and nothing
// else for the page to call; the rest is the web platform with Opencord
// standing in: dialogs, links and the engine's file chooser go through the
// native side, the rest through the messages below.
//
// A framed document (another website's) gets none of that:
// only WebRTC is taken from it.
//
// Page → app: send, error, upload_start, upload_chunk, upload_end,
// pick_files, fullscreen, read_clipboard. App → page, through
// `__opencordReceive`: event, uploaded, picked, theme, fullscreen_exit,
// clipboard.
(function (start) {
  'use strict';

  const win = window;
  const doc = win.document;
  const defineProperty = Object.defineProperty;
  const freeze = Object.freeze;
  const stringify = JSON.stringify;
  const parse = JSON.parse;
  const apply = Reflect.apply;
  const CHUNK_BYTES = 256 * 1024;

  // Where messages go: WebKit's script message handler (Linux, macOS) or
  // WebView2's. Taken now, before the page's own scripts run.
  const webkitHandler =
    win.webkit && win.webkit.messageHandlers && win.webkit.messageHandlers.opencord;
  const webview = win.chrome && win.chrome.webview;
  const postTo = webkitHandler
    ? webkitHandler.postMessage
    : webview
      ? webview.postMessage
      : null;
  const postTarget = webkitHandler || webview;

  function post(message) {
    if (postTo) apply(postTo, postTarget, [stringify(message)]);
  }

  // WebRTC can show the viewer's address to any STUN server: gone before
  // the page runs (design §7.1).
  for (const name of [
    'RTCPeerConnection',
    'webkitRTCPeerConnection',
    'RTCDataChannel',
    'RTCSessionDescription',
    'RTCIceCandidate',
    'RTCRtpSender',
    'RTCRtpReceiver',
    'RTCRtpTransceiver',
    'RTCDtlsTransport',
    'RTCIceTransport',
    'RTCSctpTransport',
    'RTCCertificate',
    'RTCDTMFSender',
    'RTCPeerConnectionIceEvent',
    'RTCTrackEvent',
    'RTCDataChannelEvent',
    'RTCError',
    'RTCErrorEvent',
    'RTCStatsReport',
    'RTCEncodedAudioFrame',
    'RTCEncodedVideoFrame',
  ]) {
    try {
      defineProperty(win, name, {
        value: undefined,
        writable: false,
        configurable: false,
        enumerable: false,
      });
    } catch (error) {
      // Already locked by the engine: then it was never there.
    }
  }

  // Everything below is the plugin's own page's. `top` can't be redefined.
  if (win.top !== win) return;

  // A page loaded from its note gets its `sessionStorage` back before its
  // own scripts run: the core answers this once, to the view's first
  // document. Anything going wrong leaves the page to start without it.
  if (start.restoreSession === true) {
    try {
      const request = new win.XMLHttpRequest();
      request.open('GET', '/_opencord/session', false);
      request.send();
      if (request.status === 200) {
        const pairs = parse(request.responseText);
        const storage = win.sessionStorage;
        for (const pair of Array.isArray(pairs) ? pairs : []) {
          if (Array.isArray(pair) && typeof pair[0] === 'string' && typeof pair[1] === 'string') {
            storage.setItem(pair[0], pair[1]);
          }
        }
      }
    } catch (error) {
      // No session: the page starts as it would without a note.
    }
  }

  let nextId = 1;
  const listeners = new Map();
  const uploads = new Map();
  const clipboardReads = new Map();
  const picks = new Map();

  // Uncaught errors and rejected promises go to the plugin's log.
  win.addEventListener('error', (event) => {
    const error = event.error;
    post({
      t: 'error',
      message: String((error && error.message) || event.message || 'error'),
      stack: String((error && error.stack) || ''),
    });
  });
  win.addEventListener('unhandledrejection', (event) => {
    const reason = event.reason;
    post({
      t: 'error',
      message: String((reason && reason.message) || reason),
      stack: String((reason && reason.stack) || ''),
    });
  });

  // The theme: `data-opencord-theme` and the `--opencord-*` variables on
  // <html>, now and on every change.
  function applyTheme(theme) {
    const root = doc.documentElement;
    if (!theme || !root) return;
    root.dataset.opencordTheme = theme.mode;
    const vars = theme.vars || {};
    for (const name of Object.keys(vars)) {
      if (name.startsWith('--opencord-')) root.style.setProperty(name, String(vars[name]));
    }
  }
  let theme = start.theme;
  if (doc.documentElement) {
    applyTheme(theme);
  } else {
    doc.addEventListener('readystatechange', () => applyTheme(theme), { once: true });
  }

  // Fullscreen inside the area: the element covers the page, never the
  // window (design §3, item 6). The engine's own is refused natively.
  const FULLSCREEN_CLASS = 'opencord-fullscreen';
  let fullscreenElement = null;
  function fullscreenStyle() {
    if (!doc.head || doc.getElementById('opencord-fullscreen-style')) return;
    const style = doc.createElement('style');
    style.id = 'opencord-fullscreen-style';
    style.textContent =
      '.' + FULLSCREEN_CLASS + '{position:fixed!important;inset:0!important;' +
      'width:100%!important;height:100%!important;max-width:none!important;' +
      'max-height:none!important;margin:0!important;z-index:2147483647!important;' +
      'box-sizing:border-box!important}';
    doc.head.appendChild(style);
  }
  function fire(target, type) {
    if (target && typeof Event === 'function') {
      target.dispatchEvent(new Event(type, { bubbles: true }));
    }
  }
  function enterFullscreen(element) {
    if (fullscreenElement === element) return Promise.resolve();
    if (fullscreenElement) fullscreenElement.classList.remove(FULLSCREEN_CLASS);
    fullscreenStyle();
    fullscreenElement = element;
    element.classList.add(FULLSCREEN_CLASS);
    post({ t: 'fullscreen', on: true });
    fire(element, 'fullscreenchange');
    return Promise.resolve();
  }
  function exitFullscreen(tell) {
    const element = fullscreenElement;
    if (!element) return Promise.resolve();
    fullscreenElement = null;
    element.classList.remove(FULLSCREEN_CLASS);
    if (tell) post({ t: 'fullscreen', on: false });
    fire(element, 'fullscreenchange');
    return Promise.resolve();
  }
  if (typeof Element !== 'undefined') {
    const request = function () {
      return enterFullscreen(this);
    };
    for (const name of ['requestFullscreen', 'webkitRequestFullscreen', 'webkitRequestFullScreen']) {
      defineProperty(Element.prototype, name, { value: request, configurable: false, writable: false });
    }
  }
  if (typeof Document !== 'undefined') {
    const exit = () => exitFullscreen(true);
    for (const name of ['exitFullscreen', 'webkitExitFullscreen', 'webkitCancelFullScreen']) {
      defineProperty(Document.prototype, name, { value: exit, configurable: false, writable: false });
    }
    for (const name of ['fullscreenElement', 'webkitFullscreenElement', 'webkitCurrentFullScreenElement']) {
      defineProperty(Document.prototype, name, { get: () => fullscreenElement, configurable: false });
    }
    for (const name of ['fullscreenEnabled', 'webkitFullscreenEnabled']) {
      defineProperty(Document.prototype, name, { get: () => true, configurable: false });
    }
  }
  doc.addEventListener(
    'keydown',
    (event) => {
      if (event.key === 'Escape' && fullscreenElement) exitFullscreen(true);
    },
    true,
  );

  // File inputs, where the engine has no file chooser hook (Windows): a
  // click, `click()` or `showPicker()` asks Opencord's picker instead.
  function accepted(input) {
    return String(input.accept || '')
      .split(',')
      .map((part) => part.trim())
      .filter((part) => part.length > 0);
  }
  function askForFiles(input) {
    const id = nextId++;
    picks.set(id, input);
    post({ t: 'pick_files', id, accept: accepted(input), multiple: !!input.multiple });
  }
  function isFileInput(element) {
    return (
      typeof HTMLInputElement !== 'undefined' &&
      element instanceof HTMLInputElement &&
      String(element.type).toLowerCase() === 'file'
    );
  }
  if (start.fileInputs === 'bridge' && typeof HTMLInputElement !== 'undefined') {
    const proto = HTMLInputElement.prototype;
    const nativeClick = proto.click;
    const nativeShowPicker = proto.showPicker;
    defineProperty(proto, 'click', {
      value: function () {
        if (isFileInput(this)) {
          if (!this.disabled) askForFiles(this);
          return undefined;
        }
        return apply(nativeClick, this, []);
      },
      configurable: false,
      writable: false,
    });
    defineProperty(proto, 'showPicker', {
      value: function () {
        if (isFileInput(this)) {
          if (!this.disabled) askForFiles(this);
          return undefined;
        }
        return nativeShowPicker ? apply(nativeShowPicker, this, []) : undefined;
      },
      configurable: false,
      writable: false,
    });
    // A press on the input, or on a label for one.
    doc.addEventListener(
      'click',
      (event) => {
        let target = event.target;
        if (typeof HTMLLabelElement !== 'undefined' && target && target.closest) {
          const label = target.closest('label');
          if (label && label.control && isFileInput(label.control)) target = label.control;
        }
        if (isFileInput(target)) {
          event.preventDefault();
          if (!target.disabled) askForFiles(target);
        }
      },
      true,
    );
  }

  // A picked file in pieces: above 64 MB a file comes only with `Range`, a
  // piece per answer. An answer of the whole file (200) is taken as it is.
  async function pickedParts(token) {
    const url = '/_opencord/picked/' + encodeURIComponent(token);
    const parts = [];
    let total = 0;
    let size = null;
    while (size === null || total < size) {
      const response = await fetch(url, { headers: { Range: 'bytes=' + total + '-' } });
      if (response.status === 200) return [await response.blob()];
      const range = response.headers.get('Content-Range') || '';
      if (response.status === 416 && total === 0 && range === 'bytes */0') return [];
      if (response.status !== 206) throw new Error('a picked file could not be read');
      size = Number(range.split('/')[1]);
      const part = await response.blob();
      if (part.size === 0) throw new Error('a picked file could not be read');
      parts.push(part);
      total += part.size;
    }
    return parts;
  }
  async function filesFrom(list) {
    const files = [];
    for (const item of list) {
      const parts = await pickedParts(item.token);
      files.push(new File(parts, item.name, { type: item.type || '' }));
    }
    return files;
  }
  async function deliverPicked(input, message) {
    if (message.cancelled) {
      fire(input, 'cancel');
      return;
    }
    const files = await filesFrom(message.files || []);
    const transfer = new DataTransfer();
    for (const file of files) transfer.items.add(file);
    input.files = transfer.files;
    fire(input, 'input');
    fire(input, 'change');
  }

  function base64(bytes) {
    let text = '';
    for (let i = 0; i < bytes.length; i += 0x8000) {
      text += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
    }
    return btoa(text);
  }

  async function sendChunks(id, blob) {
    let seq = 0;
    for (let offset = 0; offset < blob.size; offset += CHUNK_BYTES) {
      if (!uploads.has(id)) return; // Refused or answered meanwhile.
      const part = new Uint8Array(await blob.slice(offset, offset + CHUNK_BYTES).arrayBuffer());
      post({ t: 'upload_chunk', id, seq: seq++, data: base64(part) });
    }
    if (uploads.has(id)) post({ t: 'upload_end', id });
  }

  // Messages from the app.
  function receive(message) {
    const data = typeof message === 'string' ? parse(message) : message;
    if (!data || typeof data !== 'object') return;
    switch (data.t) {
      case 'event': {
        const set = listeners.get(String(data.name));
        if (!set) return;
        for (const listener of Array.from(set)) {
          try {
            listener(data.data);
          } catch (error) {
            setTimeout(() => {
              throw error;
            });
          }
        }
        return;
      }
      case 'uploaded': {
        const waiting = uploads.get(data.id);
        if (!waiting) return;
        uploads.delete(data.id);
        if (data.error) waiting.reject(new Error(String(data.error)));
        else waiting.resolve(freeze({ name: String(data.name), size: Number(data.size) }));
        return;
      }
      case 'picked': {
        const input = picks.get(data.id);
        if (!input) return;
        picks.delete(data.id);
        deliverPicked(input, data).catch((error) => {
          post({ t: 'error', message: String(error.message || error), stack: String(error.stack || '') });
        });
        return;
      }
      case 'theme':
        theme = { mode: data.mode, vars: data.vars };
        applyTheme(theme);
        return;
      case 'fullscreen_exit':
        exitFullscreen(false);
        return;
      case 'clipboard': {
        const waiting = clipboardReads.get(data.id);
        if (!waiting) return;
        clipboardReads.delete(data.id);
        waiting(typeof data.text === 'string' ? data.text : null);
        return;
      }
      default:
    }
  }
  defineProperty(win, '__opencordReceive', {
    value: receive,
    writable: false,
    configurable: false,
    enumerable: false,
  });

  const opencord = freeze({
    send(name, data) {
      if (typeof name !== 'string' || name.length === 0) {
        throw new TypeError('opencord.send needs an event name');
      }
      post({ t: 'send', name, data: data === undefined ? null : data });
    },
    on(name, listener) {
      if (typeof name !== 'string' || typeof listener !== 'function') {
        throw new TypeError('opencord.on needs an event name and a function');
      }
      let set = listeners.get(name);
      if (!set) {
        set = new Set();
        listeners.set(name, set);
      }
      set.add(listener);
      return () => {
        set.delete(listener);
        if (set.size === 0 && listeners.get(name) === set) listeners.delete(name);
      };
    },
    upload(file, name) {
      if (!(file instanceof Blob)) {
        return Promise.reject(new TypeError('opencord.upload needs a File or Blob'));
      }
      const id = nextId++;
      const fileName = String(name || file.name || 'file');
      return new Promise((resolve, reject) => {
        uploads.set(id, { resolve, reject });
        post({ t: 'upload_start', id, name: fileName, size: file.size, type: file.type || '' });
        sendChunks(id, file).catch((error) => {
          if (!uploads.has(id)) return;
          uploads.delete(id);
          reject(error);
        });
      });
    },
    readClipboard() {
      const id = nextId++;
      return new Promise((resolve) => {
        clipboardReads.set(id, resolve);
        post({ t: 'read_clipboard', id });
      });
    },
  });
  defineProperty(win, 'opencord', {
    value: opencord,
    writable: false,
    configurable: false,
    enumerable: true,
  });
})
