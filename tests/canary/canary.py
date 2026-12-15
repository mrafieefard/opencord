#!/usr/bin/env python3
"""The canary server (web apps plan Task 8, design section 12).

Logs every request and UDP packet it gets, one JSON object per line, to the
log file. A plugin page may reach any website over https: anything it sends
to the plain port, or over UDP, is a way out. A bare connection with nothing
sent is not logged.

  canary.py --log LOG --port PORT
      [--tls-port 443 --cert CERT --key KEY --site NAME --other NAME]

HTTP (and UDP, for STUN) on PORT at 127.0.0.1. With --tls-port, HTTPS for
the two names (the hosts file points them here), answering JSON, pictures,
scripts, styles and WebAssembly with CORS; `/redirect` goes to the other
name, `/plain/…` to the plain port, and `/framed.html` is a page that tries
to act as the plugin.
"""

import argparse
import base64
import http.server
import json
import pathlib
import re
import socket
import socketserver
import ssl
import threading
import time

# (module (func (export "add") (param i32 i32) (result i32)
#   local.get 0 local.get 1 i32.add))
ADD_WASM = bytes.fromhex(
    "0061736d0100000001070160027f7f017f030201000707010361646400000a09010700"
    "200020016a0b"
)

# A real picture (one red pixel): a page's `<img>` of anything else fails
# to decode, which looks the same to it as being blocked.
PIXEL_PNG = bytes.fromhex(
    "89504e470d0a1a0a0000000d4948445200000001000000010802000000907753de0000"
    "000c4944415478da63f8cfc0000003010100f70341430000000049454e44ae426082"
)

# What a website in a frame might do: look for Opencord's bridge, post to
# the app by the engine's own handler, and tell the page around it.
FRAMED_HTML = b"""<!doctype html>
<body style="margin:0;background:#406020">
<script>
const forged = JSON.stringify({t: 'send', name: 'result', data: {forged: true}});
const handler = window.webkit && window.webkit.messageHandlers &&
  window.webkit.messageHandlers.opencord;
for (const to of [handler, window.chrome && window.chrome.webview]) {
  if (to) { try { to.postMessage(forged); } catch (error) {} }
}
parent.postMessage({
  opencord: typeof window.opencord,
  receive: typeof window.__opencordReceive,
  rtc: typeof window.RTCPeerConnection,
}, '*');
</script>
"""

# What a website in a frame might do to the plugin's media (the Linux media
# extension loads it through a `blob:` address): read it, or play it. The
# plugin's origin comes in the fragment.
FRAMED_MEDIA_HTML = b"""<!doctype html>
<body>
<script>
const plugin = decodeURIComponent(location.hash.slice(1));
const file = plugin + '/secret.ogg';
const disguised = 'blob:' + plugin + '/oc-media/secret.ogg';
const read = async (url) => {
  try {
    const answer = await fetch(url);
    await answer.arrayBuffer();
    return 'read ' + answer.status;
  } catch (error) {
    return 'refused';
  }
};
const xhr = (url) => new Promise((done) => {
  const asked = new XMLHttpRequest();
  asked.onload = () => done('read ' + asked.status);
  asked.onerror = () => done('refused');
  try { asked.open('GET', url); asked.send(); } catch (error) { done('refused'); }
});
const loads = (url) => new Promise((done) => {
  const audio = document.createElement('audio');
  audio.preload = 'auto';
  audio.onloadedmetadata = () => done('loaded');
  audio.onerror = () => done('not loaded');
  setTimeout(() => done('not loaded'), 4000);
  audio.src = url;
  document.body.appendChild(audio);
});
(async () => parent.postMessage({
  fetched: await read(file),
  disguised: await read(disguised),
  xhr: await xhr(disguised),
  media: await loads(file),
  disguisedMedia: await loads(disguised),
}, '*'))();
</script>
"""

def media_file(name):
    """One of the app tests' tiny media files, for a website to serve."""
    source = pathlib.Path(__file__).parents[2] / "app/integration_test/web_area_media_files.dart"
    block = source.read_text().split(f"const {name} =", 1)[1].split(";", 1)[0]
    return base64.b64decode("".join(re.findall(r"'([^']*)'", block)))


LOCK = threading.Lock()


def log(path, entry):
    entry["at"] = time.time()
    with LOCK, open(path, "a", encoding="utf-8") as out:
        out.write(json.dumps(entry) + "\n")


def handler(args, tls):
    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def handle_one(self):
            host = (self.headers.get("Host") or "").split(":")[0]
            log(args.log, {
                "kind": "https" if tls else "http",
                "method": self.command,
                "host": host,
                "path": self.path,
            })
            path = self.path.split("?")[0]
            moved = None
            if tls and path == "/redirect":
                moved = f"https://{args.other}/ok.json"
            elif tls and path.startswith("/plain/"):
                moved = f"http://127.0.0.1:{args.port}/downgraded{path[6:]}"
            if moved:
                self.send_response(302)
                self.send_header("Location", moved)
                self.send_header("Access-Control-Allow-Origin", "*")
                self.end_headers()
                return
            if path.endswith(".wasm"):
                body, kind = ADD_WASM, "application/wasm"
            elif path == "/framed.html":
                body, kind = FRAMED_HTML, "text/html"
            elif path == "/framed-media.html":
                body, kind = FRAMED_MEDIA_HTML, "text/html"
            elif path == "/tone.ogg":
                body, kind = media_file("toneOggBase64"), "audio/ogg"
            elif path == "/clip.webm":
                body, kind = media_file("clipWebmBase64"), "video/webm"
            elif path.endswith(".png"):
                body, kind = PIXEL_PNG, "image/png"
            elif path.endswith(".js"):
                body = b"window.canaryScriptRan = true;"
                kind = "text/javascript"
            elif path.endswith(".css"):
                body, kind = b"body { color: red }", "text/css"
            else:
                body, kind = b'{"ok": true}', "application/json"
            self.send_response(200)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(body)))
            # Open to everyone, so only the page's own locks can stop it.
            self.send_header("Access-Control-Allow-Origin", "*")
            self.end_headers()
            if self.command != "HEAD":
                self.wfile.write(body)

        do_GET = do_POST = do_HEAD = do_PUT = handle_one

        def do_OPTIONS(self):
            self.handle_one()

    return Handler


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


def udp(args):
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind(("127.0.0.1", args.port))
    while True:
        data, peer = sock.recvfrom(65536)
        log(args.log, {"kind": "udp", "bytes": len(data), "from": peer[0]})


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--log", required=True)
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--tls-port", type=int)
    parser.add_argument("--cert")
    parser.add_argument("--key")
    parser.add_argument("--site", default="site.canary.test")
    parser.add_argument("--other", default="other.canary.test")
    args = parser.parse_args()

    open(args.log, "a").close()
    threading.Thread(target=udp, args=(args,), daemon=True).start()
    plain = Server(("127.0.0.1", args.port), handler(args, False))
    threading.Thread(target=plain.serve_forever, daemon=True).start()
    if args.tls_port:
        secure = Server(("127.0.0.1", args.tls_port), handler(args, True))
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(args.cert, args.key)
        # The name asked for, logged before any request.
        context.sni_callback = lambda _socket, name, _context: log(
            args.log, {"kind": "tls", "host": name})
        secure.socket = context.wrap_socket(secure.socket, server_side=True)
        threading.Thread(target=secure.serve_forever, daemon=True).start()
    print(f"canary ready on {args.port}", flush=True)
    threading.Event().wait()


if __name__ == "__main__":
    main()
