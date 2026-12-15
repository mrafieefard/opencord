# Linux: plugin pages drawn inside Opencord through a private Wayland compositor (experimental)

Date: 2026-12-11. Status: approved by the owner 2026-12-11. Plan: `../plans/2026-12-11-linux-compositor-pages.md`.

Replaces `2026-12-10-linux-wpe-experimental-design.md`, which the owner dropped on 2026-12-11. Builds on PR #68
(`2026-12-09-plugin-pages-smooth-and-kept-design.md`): a texture page is the way Windows already draws one.

## 1. Why

On Linux a plugin page is a WebKitGTK widget laid over Flutter's drawing. Nothing Flutter draws can appear over it, so a
menu, dialog or toast swaps the page for a still picture and the page looks frozen.

Telegram Desktop avoids this on Wayland (`desktop-app/lib_webview`, `webview_linux_compositor.cpp`). It runs WebKitGTK
in a **helper process** connected to a **small Wayland compositor inside the app**. The page arrives as a picture that
the app draws like any other item, so the app's menus go over it. This design does the same for Flutter, which has no
compositor of its own.

Ubuntu removed WPE WebKit in 2022, so WPE (the earlier plan) could not reach most users. WebKitGTK is on every
distribution, and a throwaway trial (§8) showed this way working, Ubuntu 24.04 included.

## 2. Goals

- A switch, **User settings → Windows & behavior → Plugin pages → "Draw plugin pages inside Opencord (experimental)"**,
  on Linux only, **off by default**.
- On, on a Wayland session: a plugin page is drawn inside Opencord's window. Menus, popovers, dialogs and toasts draw
  over the live page, and its sound plays.
- Off, on X11, or if the helper can't start: today's floating page, and the log and the settings row say why. On X11 the
  row says "Not available on X11 sessions yet."
- A plugin's pages behave as one: sharing storage, cookies and sound as they do today.
- The page keeps today's content policy and sandbox, written once.

**Not goals:** X11 sessions (they keep today's floating page; see §9); input methods; dropping files on a page;
screen-reader support; fractional-scale sharpness; making it the default; other platforms.

**Must not happen:** any change with the switch off; a window of the helper appearing on the user's desktop; a weaker
content policy or sandbox with it on; the app going down because the helper or the page misbehaves.

## 3. Approaches

| | How | For | Against |
|---|---|---|---|
| **A (chosen)** | WebKitGTK in a helper process, drawn into a texture through our own small Wayland compositor | Every distribution; the page rules already exist; a helper crash stays outside the app; fallback is per plugin | We write and own a compositor; one more process per plugin |
| B | WPE WebKit in a second library | Frames come without a compositor | Only distributions that package WPE 2.54 or newer (not Ubuntu, not Debian stable); needs a separate CI build. Dropped by the owner |
| C | Today's floating page, swapped for a picture when covered | Nothing to build | The page stops while covered |
| D | Chromium through CEF | Draws into a texture on every system | Ships Chromium: a download of roughly 100 MB or more, and its security releases. Not pursued |

Gecko (Firefox's engine) is not offered for building into desktop applications.

## 4. Design

### 4.1 Parts

```
Opencord                                          Helper (one per plugin)
┌────────────────────────────────┐   pictures   ┌──────────────────────┐
│ Flutter window                  │◄─────────────│ GTK window           │
│  └ the page: a Texture          │   input      │  └ WebKitGTK page    │
│ Compositor (in the Linux plugin)│─────────────►│   (the existing page │
│ Control channel                 │◄────────────►│    library, dlopen)  │
└────────────────────────────────┘   commands    └──────────────────────┘
```

- **Compositor.** In the Linux plugin, on `libwayland-server`. One private connection per helper, made with a
  `socketpair` and handed over as `WAYLAND_SOCKET`: there is no socket file. Protocols the trial needed: `wl_compositor`,
  `wl_subcompositor`, `wl_shm`, `wl_output`, `wl_seat`, `wl_data_device_manager`, `xdg_wm_base` (with popups and
  positioners), `zwp_linux_dmabuf_v1` v4 with feedback, `zwp_text_input_manager_v3` (advertised, not bridged). The helper's
  one toplevel is configured fullscreen at the page's size, so GTK draws no frame.
- **Helper.** A small program in the bundle (`lib/opencord_web_area/opencord_web_helper`), **one per plugin** (per storage
  directory): today's page library keeps one WebKit context, with its cookies and storage, per directory, and two
  WebKit processes on one directory would corrupt it. Each of the plugin's pages is one toplevel window of that helper,
  so the compositor handles several toplevels per connection. The helper starts GTK on Wayland only, loads the existing
  page library (`libopencord_web_area_webkit.so`) with `dlopen`, and gives each page's toplevel to it as the "overlay".
  The page rules, the plugin scheme, bridge, refusals, dialogs, notes and media extension are therefore **the same
  code**, not a copy. A missing WebKitGTK is a reason, as today.
- **The helper's environment is today's page process's environment, minus the real desktop's display.** It keeps the
  user's `XDG_RUNTIME_DIR` and session bus, so the sound server and portals work as they do now. `WAYLAND_SOCKET` carries
  the private connection, which libwayland uses before anything else; `WAYLAND_DISPLAY` is set to an absolute path that
  doesn't exist, so nothing is found in `XDG_RUNTIME_DIR`; `DISPLAY` is unset; `GDK_BACKEND=wayland`, and the helper
  exits if GDK isn't on Wayland. Sound is a current feature (the media extension), so it is tested.
- **Control channel.** A second `socketpair` carrying the page library's calls and events (create, post, reload, take
  note, answer fetch, dialog and file answers, load and navigation events, bridge messages, errors). Messages are
  length-framed and bounded. The app treats everything from the helper as untrusted.
- **Texture page.** In the plugin: one `FlTextureGL` per page. Frames are imported from DMA-BUF straight into Flutter's
  GL context when the helper draws on the render node Flutter uses (the compositor finds it from Flutter's EGL display
  and advertises it as the dmabuf main device); otherwise read back and uploaded. Without GPU buffers, shared memory.
- **Dart.** `WebAreaTexture` as on Windows: pointer events, cursor names, a focus node (§4.3). The switch row, the
  per-page `create` argument, and the error-state hint.

### 4.2 Choosing and falling back

- Dart asks the plugin once whether this session can do it (Wayland host, helper present, `libwayland-server` usable)
  and shows the answer in the settings row. An environment variable, `OC_WEB_FORCE_COMPOSITOR=1`, makes the answer yes on
  X11, for tests under Xvfb only; it is not documented to users.
- **The choice is per plugin, made when its first page opens, and holds until its last page closes.** With the switch
  on and the answer yes, the plugin starts a helper. If the helper can't start, doesn't connect, or fails before its
  first frame, that plugin's pages are created floating, in the same run, and the log says why. They can't be split
  between the two kinds, because both would use one storage directory. A helper that dies later puts its pages in
  their error state, as a crashed page is today (and hints at the switch); the next page opened starts a new helper.
- Because the helper is a separate process, the app never loads WebKit types for such a plugin. Turning the switch on or
  off applies to plugins opened afterwards; there is no restart.

### 4.3 Input and focus

- Pointer, wheel and touch events go through the existing `pointer` channel calls and become `wl_pointer` events.
- **Keys:** while a texture page has Flutter's focus, keys on the GTK window go to the page, except the shortcuts the app
  registers with `setShortcuts`, which are reported as today. Nothing else leaves the page: Tab and Escape belong to
  the page, as in today's floating page, and the way out is a click elsewhere or an app shortcut. The host's keymap is
  sent to the helper, not a fixed US one, and key repeat comes from one place only (the helper's GTK).
- **Focus** belongs to Flutter: the page's own `FocusNode` takes it on a press, gives it up when a text field is
  focused or the page is covered or non-interactive, and tells the helper (`wl_keyboard.leave`, held keys released).
- **Cursor:** the page's cursor image becomes a Flutter cursor for its region.
- **Clipboard:** text in both directions through the host clipboard; the page cannot read the clipboard on its own (the
  existing refusal stays).
- **Popups** (`<select>`, the context menu) are `xdg_popup`s. The compositor constrains them to the page's area, so
  they never overflow it, and draws them as further textures over the page.

### 4.4 The compositor faces untrusted code

The helper holds web content, and the compositor runs in the app, which holds the user's keys. So:
- only the interfaces above exist; the global list is a fixed allow-list;
- the number of surfaces, popups, buffers and the size of each are capped; every request is validated;
- a protocol error disconnects that client, never the app;
- a test client that sends garbage and oversized requests runs in CI, and the app must go on.

### 4.5 Shipping

CI's Linux client job already installs the WebKitGTK and GStreamer development packages. It also needs
`libwayland-dev` and the protocol scanner; the protocol XML files are kept in the repository so the distribution's
`wayland-protocols` version doesn't matter. No separate container job and no optional files: the helper is part of the
Linux bundle like the existing library. At run time it needs only what the existing library needs, plus the system's
`libwayland-server` (present wherever Mesa and GTK are).

## 5. Testing

- Package tests on the fake platform: the per-page choice, the fallback, the setting, the focus node.
- The web area smoke tests, the Linux tests and the **canary leak test run with the switch on** in CI under Xvfb (the
  compositor doesn't care about the host), with the texture surface asserted so a silent fallback fails them.
- A **hostile-client test** for §4.4, and a helper that is killed mid-page (the page shows its error state; the app
  goes on).
- The canary's sound test (`audio_and_video_play_from_the_plugins_own_address`) runs against the helper, and two pages of
  one plugin are shown to share one helper and one storage directory.
- Under Xvfb the tests set `OC_WEB_FORCE_COMPOSITOR=1`; CI has no Wayland host.
- Mutation proofs, as the earlier plans: the content policy in the helper must be shown to guard (allow every
  navigation and see a test fail).
- A live check with members at 15–25 ms and up to 150 ms, switch off and on. The owner's real Wayland desktop, with GPU
  frames and a real keyboard layout, is checked by hand (a script from the trial exists).
- **Frame read-back is measured, not tuned:** processor use and frame rate with GPU import and with read-back, recorded
  in the ledger. There is no target; "experimental" covers the result.

## 6. Known limits of the first version

Said in the switch's subtitle, in plain words:
- on X11 sessions pages stay as today (owner, 2026-12-11): menus over a page still swap it for a still picture;
- no input methods (typing Chinese or Japanese, for example);
- no dropping files on a page, or dragging out of one;
- pages may look soft at 125% and 150% display scale (GTK 3 draws at whole scales only);
- a page's popups use the system's GTK look, not Opencord's;
- uses more memory (one helper per plugin) and, without a usable GPU path, more processor.

Not explored: screen readers (the page's accessibility tree belongs to the helper).

## 7. Order of work

1. The helper, the compositor and a page drawn in a texture, behind the switch; the fallback.
2. Pointer, keys, focus, cursor, clipboard, popups.
3. The page library's behaviour through the control channel, with the canary and smoke tests passing.
4. The hostile-client test, CI, docs and the live check.

The work builds on PR #68's branch (`feat/plugin-pages`), which has the texture surface and the kept pages. **The first
commit imports the trial's sources** (compositor, GPU helper, helper, headless driver, test page) into the plugin as
the starting point, and its `FINDINGS.md` into `docs/`: the trial lives only on this machine and the plan must not
depend on it. From the dropped WPE work (`feat/linux-wpe`, local, commits `d5797704` and `a546fc05`) the switch row,
the engine status and `blur` calls and the fix for a page closed while its view is made are redone from those diffs;
the engine loader and the WPE library are not needed.

## 8. The trial

`~/dev/webkit-compositor-spike` (its own repository; `FINDINGS.md`; not part of the product). A hand-written compositor
of about 1,150 lines on `libwayland-server`, a GTK 3 + WebKitGTK 4.1 helper, a Flutter runner, and a headless driver.
Observed: dmabuf (Intel and NVIDIA) and shared-memory frames; animation under an open Flutter menu; pointer, wheel,
typing, `<select>`, the context menu; scale 2; an X11 host and a private KWin Wayland host; text clipboard; cursor shapes;
WebKit's sandbox; build and run on Ubuntu 24.04 in a container. Not observed: the owner's real desktop, input on a
Wayland host, the cost of reading frames back, a real input method. It is throwaway code: the design carries over, the
code is a starting point.

## 9. Left to the builder

- **Hand-written C++ or Smithay (Rust).** The trial's hand-written compositor is the starting point, with no new
  dependency. Smithay gives data-device, drag and drop, text input and popup grabs, and memory safety, at the price of a
  larger dependency and a Rust-to-C++ hand-off for textures. The plan should keep hand-written for this version and
  say when to revisit (drag and drop or input methods).
- **X11 sessions.** The trial showed the compositor works there too, with frames read back or imported directly when
  linear. This version keeps today's floating page on X11; the cost of reading back every frame was not measured.
- **Explicit sync.** The trial used implicit sync, on short runs; NVIDIA's explicit sync protocol should be looked at
  before the switch leaves "experimental".
- **Where popups draw** if the area's edge makes constrained popups cramped (a Flutter `Overlay` instead).
- **Ubuntu's AppArmor restriction on user namespaces** may stop WebKit's sandbox in the helper as it could today;
  CI already prints whether `bwrap` works on its runner.
