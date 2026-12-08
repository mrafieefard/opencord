#!/usr/bin/env python3
"""The canary server (web apps plan Task 8, design section 12).

Logs every TCP request and UDP packet it gets, one JSON object per line,
to the log file. A plugin page may reach it only as the listed site: over
HTTPS, with the listed name. Anything else in the log is a way out.

  canary.py --log LOG --port PORT
      [--tls-port 443 --cert CERT --key KEY
       --listed NAME --unlisted NAME --framed NAME]

HTTP (and UDP, for STUN) on PORT at 127.0.0.1. With --tls-port, HTTPS for
the names (the hosts file points them here); the listed one answers
`/ok.json`, `/add.wasm` (with CORS) and `/redirect` (to the unlisted name),
and the framed one `/framed.html`, a page that tries to act as the plugin.
"""

import argparse
import http.server
import json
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
            listed = tls and host == args.listed
            path = self.path.split("?")[0]
            if listed and path == "/redirect":
                self.send_response(302)
                self.send_header(
                    "Location", f"https://{args.unlisted}/redirected.json")
                self.send_header("Access-Control-Allow-Origin", "*")
                self.end_headers()
                return
            if listed and path == "/add.wasm":
                body, kind = ADD_WASM, "application/wasm"
            elif path == "/framed.html":
                body, kind = FRAMED_HTML, "text/html"
            elif path.endswith(".png"):
                body, kind = PIXEL_PNG, "image/png"
            elif path.endswith(".js"):
                body = b"window.canaryScriptRan = true;"
                kind = "text/javascript"
            elif path.endswith(".css"):
                body, kind = b"body { color: red }", "text/css"
            elif path.endswith(".wasm"):
                body, kind = ADD_WASM, "application/wasm"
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
    # Set on the plain port: a connection is a way out even if no request
    # follows it (a preconnect).
    log_to = None

    def get_request(self):
        request = super().get_request()
        if self.log_to:
            log(self.log_to, {"kind": "tcp"})
        return request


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
    parser.add_argument("--listed", default="listed.canary.test")
    parser.add_argument("--unlisted", default="unlisted.canary.test")
    parser.add_argument("--framed", default="framed.canary.test")
    args = parser.parse_args()

    open(args.log, "a").close()
    threading.Thread(target=udp, args=(args,), daemon=True).start()
    plain = Server(("127.0.0.1", args.port), handler(args, False))
    plain.log_to = args.log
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
