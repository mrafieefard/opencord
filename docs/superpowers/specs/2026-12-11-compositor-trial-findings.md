> Copied from the throwaway trial (`~/dev/webkit-compositor-spike/FINDINGS.md`, 2026-12-11). Paths below are the trial's; the product code starts in `app/packages/opencord_web_area/linux/compositor/`.

# WebKitGTK inside Flutter through our own Wayland compositor: findings

Throwaway trial, 2026-12-11. All code is in this folder; nothing went into the product.

## Verdict: works, with limits

A WebKitGTK 4.1 helper process, connected over a private socketpair (`WAYLAND_SOCKET`), runs as a client of a small hand-written compositor inside the Flutter runner. Its surfaces show up as Flutter `Texture`s, and Flutter menus draw over them.

These worked here:
- GPU buffers (linux-dmabuf v4) and shared memory.
- Animation under an open Flutter menu.
- Pointer, wheel and keyboard input.
- `<select>` and context-menu popups, placed correctly.
- Cursor shapes.
- Text clipboard in both directions.
- Input-method commit and preedit, at the protocol level.
- Scale 2.
- X11 host (Xvfb) and Wayland host (a private headless KWin), on Intel, NVIDIA, and Intel-page-on-NVIDIA-Flutter.
- WebKit's bubblewrap sandbox.
- Build and run on Ubuntu 24.04.

The limits are work the product still has to build, not blockers:
- Input-method bridge to the host's IBus/Fcitx.
- Drag and drop.
- Keyboard layout and key repeat.
- Popups that overflow the web area.
- Dialogs the helper opens as new windows.
- Accessibility.

Not checked: anything on the owner's real desktop session (see `run-on-desktop.sh`).

Labels used below: **[observed]** means I ran it and saw it. **[inferred]** means I reasoned it out without running it.

## What was built

| Piece | Path | Size |
|---|---|---|
| Compositor (libwayland-server) | `compositor/spike_compositor.cc` | ~1150 lines |
| GBM/EGL render-node helper: format list, dmabuf readback thread | `compositor/spike_gpu.cc` | |
| Helper: GTK3 window + WebKitWebView, `GDK_BACKEND=wayland` | `helper/helper.c` | |
| Headless driver: runs compositor + helper with no Flutter, scripted input, composited PNGs | `driver/driver.cc` | |
| Flutter app: one `FlTextureGL` per view, method channel for layout, pointer, focus and views | `app/linux/runner/web_host.cc`, `app/lib/main.dart` | |
| Test page: animation, `<select>`, inputs, scroll box, cursor boxes, 1-px lines, 9-px text, event log | `page/test.html` | |

Scripts:
- `run-xvfb.sh`: X11 host in Xvfb, driven by xdotool.
- `run-kwin.sh`: Wayland host in `kwin_wayland --virtual` with private dirs and a private D-Bus; screenshots with spectacle.
- `docker/inside.sh`: Ubuntu 24.04 run.
- `run-on-desktop.sh`: for the owner, by hand.

Logs are in `logs/`, screenshots in `shots/`, and Ubuntu output in `docker-results/`.

How it connects:
1. The runner makes a `socketpair` and calls `wl_client_create` on one end.
2. It starts the helper with the other end as fd 3 and `WAYLAND_SOCKET=3`.
3. Fail-closed: `WAYLAND_DISPLAY=/nonexistent/...`, a private empty `XDG_RUNTIME_DIR`, and no `DISPLAY`. The helper also refuses to run if GDK isn't on Wayland.
4. No socket file exists anywhere.
5. The toplevel is configured fullscreen at the web area's size, as Telegram does, so GTK draws no decorations or shadow.

## Base chosen: hand-written on libwayland-server

**Chosen: hand-written on libwayland-server.**
- It's in the default install on Ubuntu 24.04 (libwayland-server0 1.22, pulled in by Mesa and GTK).
- It adds no dependency and works the same on X11 and Wayland hosts.
- The whole protocol surface WebKitGTK needs came to about 10 interfaces:
  - `wl_compositor` 4, `wl_subcompositor`, `wl_shm`
  - `wl_output` 3, `wl_seat` 5, `wl_data_device_manager` 3
  - `xdg_wm_base` 3 with positioner and popup
  - `zwp_linux_dmabuf_v1` 4 with feedback
  - `zwp_text_input_manager_v3`
- It drew correctly on the first shm run.
- The protocol XMLs are vendored in `protocols/`, so the build doesn't depend on the distro's wayland-protocols version.

**Rejected: wlroots.**
- It isn't installed here.
- Its API breaks every minor release (0.17 on 24.04, 0.18 and 0.19 elsewhere), so we would have to vendor it.
- It wants to own backends and renderers that we don't need.

**The real alternative for the product: Smithay (Rust).**
- The product is already Rust.
- Smithay gives data-device, DnD, text-input, popup-grab and dmabuf-feedback semantics without writing them.
- Costs: a larger dependency tree, and the frame and texture hand-off still crosses into the C++ runner.

Recommendation: keep hand-written C/C++ if the scope stays "one WebKitGTK client". Consider Smithay if DnD, IME and multi-window grow the protocol work.

## Questions

### 1. Does WebKitGTK run as a client and draw, with dmabuf and with shm? Yes, both.

**[observed]** dmabuf, on Intel renderD129:
- `driver` advertises linux-dmabuf v4, with feedback whose `main_device` is renderD129 and a format table from `eglQueryDmaBufModifiersEXT`.
- GTK's first frame is shm. Every frame after that is dmabuf: `AR24`, modifier `0x100000000000008` (Intel Y-tiled CCS), 3 planes, at 60 fps.
- The frames were read back on our own GBM/EGL context. Evidence: `shots/q1-dmabuf.png`, `logs/q1-dmabuf.log`.
- `webkit://gpu` reports "Renderer: DMABuf (Supported buffers: Hardware, Shared Memory)", render process "Platform GBM, i915". See `logs/q1-webkit-gpu-dmabuf.log`.

**[observed]** shm, with the dmabuf global not advertised (`--shm`):
- Every buffer is shm. See `shots/q1-shm.png`.
- WebKit still renders on the GPU: the render process is "Surfaceless", using NVIDIA through the default glvnd vendor. It then copies into shared memory. See `logs/q1-webkit-gpu-shm.log`.
- To get a fully CPU path, set the hardware-acceleration policy to NEVER (`SPIKE_HWACCEL_NEVER`).

**[observed]** NVIDIA end to end (KWin, Flutter, helper and compositor all on renderD128):
- dmabuf with an NVIDIA block-linear modifier (`0x300000000606014`), imported directly.
- Evidence: `shots/kwin-nvidia-*.png`.

**[observed]** GTK popups (`<select>`, context menu) always come as shm, because GTK3 menus are drawn with cairo.

### 2. Does an animating page show in the texture and keep moving under an open Flutter menu? Yes.

**[observed]** X11 host:
- Flutter's `MenuAnchor` opens over the page.
- Shots `x11-2-menu-open-a.png` and `x11-3-menu-open-b.png` were taken about 1 s apart with the menu open. The page's frame counter went from 281 to 347, and the spinner and bar moved.
- The compositor received about 60 page frames per second. Flutter showed 25–48 per second, because Flutter itself runs on llvmpipe in Xvfb.

**[observed]** Wayland host (KWin virtual, Intel):
- Same result: `kwin-intel-2-menu-open.png` and `-3-menu-open-later.png`, frame 525 then 601.
- 60 page frames per second in, about 33 shown, paced by KWin's virtual output.

### 3. Do input and popups work? Yes.

**[observed]** Headless driver (`logs/q3.log`) and Flutter on X11 through xdotool (`logs/x11.log`):
- Pointer: `pointerdown` arrives at the right page coordinates.
- Typing: "Hello spike" and "Hello X11" typed into the `<input>`, including Shift.
- Wheel: scrolls the list (`scrollTop` moves).
- Right-click: fires `contextmenu`.

**[observed]** `<select>`:
- It is an `xdg_popup` with a grab. The grab serial matches our last button serial.
- It is placed under the control using anchor and gravity from its positioner (`q3-select-open.png`, `x11-5-select-open.png`).
- Clicking an option selects it ("select -> cherry").

**[observed]** Context menu:
- Placed at the click point. Its window geometry offset (6,5) for the shadow is respected (`q3-context-menu.png`, `x11-6-context-menu.png`).
- Escape closes it.
- A press outside every page surface while a popup holds the grab sends `popup_done`.

**[observed]** Flutter side:
- Each view is a `Positioned` `Texture` with a `Listener`. Flutter's own hit-testing therefore keeps clicks on a Flutter menu from reaching the page.
- Keys go to the page through a `key-press-event` hook on the GTK window while the web area has Dart focus. The hook forwards the hardware keycode as evdev.
- A Flutter `TextField`'s tap-outside unfocus raced the web area's focus request. Asking for focus again on pointer-up fixed it. The product needs a deliberate focus design.

### 4. Does it work on X11 and on Wayland hosts? Yes; the compositor doesn't care.

**[observed]** X11 host, Xvfb:
- Flutter uses EGL on Mesa llvmpipe, so it has no DRM device. The runner chose readback: dmabuf, then our Intel GBM context, then `glReadPixels`, then `glTexImage2D`.
- With `SPIKE_LINEAR=1 SPIKE_IMPORT=direct`, a linear Intel dmabuf imported straight into llvmpipe's context with no copy step on our side (`x11-direct-linear-*.png`).

**[observed]** Wayland host, private `kwin_wayland --virtual`:
- On Intel, Flutter's EGL is on renderD129, so the runner imported the helper's dmabufs directly as `EGLImage`s into Flutter's context: zero copy. `kwin-intel-texture.png` is a readback of Flutter's own texture after a direct import.
- On NVIDIA: direct import as well.
- Flutter on NVIDIA with the page on Intel: the runner fell back to readback automatically (`logs/kwin-cross.log`).
- Input was not driven there, because KWin's virtual session has no input injection I could use. Input and popups on a Wayland host are **[inferred]** from the X11 runs: the compositor's input path doesn't depend on the host.
- **Not checked:** the owner's real KDE Wayland session, and fractional scale there (`run-on-desktop.sh`).

### 5. Scale 2: sharp and the right size? Yes.

**[observed]** Driver at scale 2:
- `wl_output.scale 2`, then `wl_surface.enter`.
- GTK reports scale 2 and commits 1600x1200 buffers for an 800x600 view. Popups come at 2x (400x368). The page sees `devicePixelRatio 2`.
- The 9-px text is sharp (`q5-scale2-crop.png`).

**[observed]** Flutter with `GDK_SCALE=2` on X11:
- 2000x1280 buffers for a 1000x640 logical web area. Shown 1:1 and sharp, popups too (`x11-scale2-detail.png`).

**[inferred]** Fractional scales (125%, 150%) are not handled well:
- GTK3 only does integer buffer scale and doesn't speak `wp_fractional_scale`.
- At 1.25 we would get 2x buffers scaled down by Flutter: slightly soft and costly. Telegram has the same limit.

### 6. Does it build and run on Ubuntu 24.04? Yes.

**[observed]** In an `ubuntu:24.04` container (24.04.5: wayland-server 1.22.0, webkit2gtk-4.1 2.52.6, GTK 3.24.41, Mesa 25.2.8, Intel render node passed in):
- Helper, driver and runner native code all built with distro packages only.
- The runner was compiled without the flutter tool, against the engine's ephemeral headers, and paired with the host-built Dart AOT bundle. The engine needs only glibc 2.18.

The same checks passed there:
- Driver shm and dmabuf: `AR24`, CCS modifier.
- Flutter on Xvfb: readback path, Flutter menu, typing, wheel, `<select>` ("cherry"), context menu, cursor shapes, page→host copy, paste into the Flutter field, paste into the page.
- Evidence: `docker-results/`, `logs/docker-ubuntu.log`.

One step didn't show in the Ubuntu run: the Flutter field's ctrl+c of "FROM-FLUTTER" never reached the page; the page pasted the older "Hello X11". The same sequence works on Arch (`logs/x11.log`). It is probably script timing (xdotool against Flutter's text field), but it is **unverified**.

The container and the `ubuntu:24.04` image were removed afterwards.

### 7. What breaks because the page is on its own "desktop"?

**Clipboard: [observed] works for text in both directions. Product cost: small to medium.**
- How it works: the page sets `wl_data_device.set_selection`, the compositor reads `text/plain;charset=utf-8` and calls `gtk_clipboard_set_text` on the host.
- The other way: a host `owner-change` becomes a `wl_data_offer` sent before keyboard enter, and the old page source gets `cancelled`.
- The cancel is required; without it GTK keeps pasting its own data.
- The product still needs:
  - other MIME types (images, HTML);
  - a lazy transfer instead of an eager copy;
  - primary selection (`zwp_primary_selection`);
  - its own clipboard permission policy (Telegram sets `javascript-can-access-clipboard` false).

**Drag and drop: [inferred] not done, and broken without work. Product cost: medium.**
- File drops from the host need host GTK drag signals mapped to `wl_data_device` enter, motion and drop, with a data offer that streams the files.
- Drags out of the page (`start_drag` is only logged) need a host `gtk_drag_begin`, plus a drag icon surface.

**Input methods: [observed] at the protocol level only. Product cost: medium.**
- GTK3 in the helper binds `zwp_text_input_v3`, enables it on focus, and sends content type and caret rectangle.
- Our `commit_string("日本語")` and `preedit_string("nihon")` showed in the page's `<input>` (`q7-preedit.png`, `q3-clip-ime.png`).
- Missing: the bridge to the host's IBus or Fcitx. That means a `GtkIMContext` on the Flutter window, fed by the page's caret rectangle, driving preedit and commit back.
- `run-on-desktop.sh` will show the input method not working.

**Keyboard layout and repeat: [inferred] a bug to fix. Product cost: small.**
- The compositor sends a fixed "us" evdev keymap. The product must send the host's keymap (xkbcommon-x11 on X11, the seat's keymap on Wayland), or non-US layouts type wrong letters.
- Repeat happens twice: we advertise a 25/600 repeat rate and also forward X11's own repeated presses. One of them must go.

**Cursor shapes: [observed] work. Product cost: small.**
- GTK3 sends bitmap cursors (`wl_pointer.set_cursor`); there is no cursor-shape protocol in GTK3.
- The runner turns them into a `GdkCursor` from a pixbuf on Flutter's window.
- XFixes reported hand (10,1), I-beam (12,12) and arrow (5,1) over the right boxes, and Flutter didn't override them in this run (`logs/x11.log`, CURSOR lines; Ubuntu run too).
- Risk: Flutter's mouse-cursor channel can set its own cursor when a `MouseRegion` changes. The texture's region should use `MouseCursor.defer`, or the product should own the cursor.

**WebKit's sandbox: [observed] works. Product cost: small.**
- `webkit_web_context_set_sandbox_enabled(TRUE)` starts the web process under bwrap. It still renders with dmabuf, and the page loads (`logs/q7-sandbox.log`).
- The web process doesn't need Wayland, because the UI process imports its buffers.
- First load took about 4 s in my private D-Bus; portals were missing there.
- **[inferred]** Ubuntu 24.04's AppArmor restriction on unprivileged user namespaces can stop bwrap for an app that isn't installed with an AppArmor profile. That is a packaging question, not checked here; the container can't tell.

**Other things found along the way:**
- **Popups that overflow the web area** draw (the Stack doesn't clip) but get no pointer events outside the web area, because Flutter hit-tests stop at the parent. Put popups in an `Overlay`. **[inferred]**
- **Dialogs** (`run-file-chooser`, `script-dialog`, permission prompts) open new toplevels in the helper. The product plugin already handles these signals (`oc_webkit.cc`). In the helper they must go to the host over IPC rather than open GTK windows; otherwise the compositor has to show extra toplevels. **[inferred]**
- **Popup look**: popups use the helper's GTK theme (here dark menus on a light page), not Flutter's.
- **Accessibility**: the page's AT-SPI tree belongs to the helper process and is not linked under the Flutter window. Not tried. **[inferred]**

## Risks

1. **Fractional scaling:** GTK3 has integer scale only (see Q5). The page will look soft at 125% and 150%.
2. **GPU device matching:** zero copy needs the helper and Flutter on the same render node.
   - The compositor must find Flutter's EGL device before it advertises dmabuf feedback; the spike defaults to renderD129.
   - Otherwise it pays a readback.
   - The spike's readback is synchronous on the main thread. It works, but its cost per frame was not measured.
   - On X11 with GLX or llvmpipe it's readback, unless the buffers are linear.
3. **Buffer synchronisation:** the spike uses implicit sync and releases a buffer when the next one is shown. Explicit sync (`linux-drm-syncobj`) on NVIDIA could show tearing or garbage if implicit fences aren't honored. Nothing went wrong here, but runs were short.
4. **Protocol surface grows** with DnD, IME, primary selection and multiple pages. This is where Smithay starts paying off.
5. **Flutter focus and keyboard ownership:** keys are taken in a GTK hook before Flutter sees them. Shortcuts the app wants while the page has focus need an explicit policy.
6. **Popup look and AppArmor/bwrap** (see Q7).

## What the real implementation needs

Rough relative size, with S < M < L:

| Piece | Size | Notes |
|---|---|---|
| Compositor core | M | surfaces, xdg toplevel and popup, positioner with flip/slide/resize, output and scale, frame pacing tied to Flutter's vsync, damage, robustness against client misbehaviour |
| dmabuf v4 and device choice | S–M | match Flutter's EGL device; feedback; fall back to shm |
| Texture bridge | M | direct `EGLImage` import; asynchronous readback fallback; buffer lifetime and fences |
| Input bridge | M | pointer, axis (value120), keyboard with the host keymap, repeat, modifiers, focus rules with Flutter |
| Popups as Flutter overlays | S–M | `Overlay` entries, hit-testing outside the area, dismissal, keyboard grab |
| Cursor | S | bitmap to `GdkCursor`; cooperate with Flutter's cursor channel |
| Clipboard | S–M | MIME types, lazy transfer, primary selection |
| Drag and drop | M | both directions, files |
| IME bridge | M | text-input-v3 to `GtkIMContext` on the host window, caret rectangle |
| Helper process | M | one client per page or several toplevels per client; crash and restart; carry over the product's WebKit features (URI schemes, message handler, downloads, permissions, dialogs over IPC, media) |
| Accessibility | L or unknown | not explored |
| Packaging | S | adds libwayland-server (already present); AppArmor/bwrap check on Ubuntu |

## Reproduce

```sh
make                                  # build/helper, build/driver
env -u DISPLAY -u WAYLAND_DISPLAY dbus-run-session -- \
  build/driver --shm -- build/helper file://$PWD/page/test.html wait:3000 shot:x quit
(cd app && flutter build linux --release)      # with the env.sh prefix
./run-xvfb.sh x11 [GDK_SCALE=2 | SPIKE_SHM=1 | SPIKE_LINEAR=1 SPIKE_IMPORT=direct]
./run-kwin.sh kwin-intel [GPU=nvidia]
```
