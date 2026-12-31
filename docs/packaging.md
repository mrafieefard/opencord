# Packaging

What each desktop build carries, what it needs on the machine, and what is still to decide before a public release. Each system also has an installer, the launcher, which keeps the app updated (docs/updater.md). CI builds all three (`.github/workflows/cicd.yml`) on every push to `beta`, `canary` and `main`, and attaches them to that push's GitHub release (docs/releasing.md). The server's packaging is `deploy/` (docs/voice.md, "Docker").

## Linux

The release is `bundle/` from `flutter build linux --release`, as a tarball.

- **Carried:** FFmpeg 9.0.2 (LGPL, H.264, MJPEG, HEVC, VP8, VP9, MPEG-4 and static dav1d 1.5.5 (BSD-2) AV1 video decoders, AAC, MP3, Opus, Vorbis, FLAC and PCM audio decoders, demuxers, parsers, bitstream filters, VA-API and NVENC encoding, swscale, and swresample for the Opus decoder), next to `libopencord_core.so`, found through its `RUNPATH` (D32); each FFmpeg library has `RUNPATH=$ORIGIN` too, so libavcodec finds libswresample, which the core doesn't link. Opus, RNNoise, DeepFilterNet and the echo canceller are built into the core.
- **Needed on the machine:** glibc 2.39 or newer (the build runs on Ubuntu 24.04), GTK 3, libva 2 (and a VA-API driver for hardware video; without one, video falls back to software), PipeWire with its PulseAudio or ALSA layer for sound, and the xdg-desktop-portal for screen sharing, the camera on Wayland, and global keybinds on Wayland. A Secret Service (GNOME Keyring or KWallet) keeps the identity key. **Optional:** WebKitGTK 4.1 (`libwebkit2gtk-4.1`), needed only to show plugin screens (web apps); without it, the rest of the app works and a plugin's screen says that it can't be shown. Sound and video in those screens use the GStreamer plugins WebKitGTK brings with it (`gst-plugins-good` for WAV and WebM).
- **Plugin pages drawn inside the app (experimental, D112):** the bundle holds a helper program, `lib/opencord_web_area/opencord_web_helper` (keep it executable), and a module, `lib/libopencord_web_area_pages.so`, beside the plugin libraries. Keep both at those places. On top of the needs above, they use the system's `libwayland-server`, `libgbm` and `libdrm` when the machine runs a Wayland session. The app doesn't link `libwayland-server` or `libgbm`: without one of them it still starts, and pages are shown as before. (`libdrm` it needs anyway, through `libva-drm`, which the carried FFmpeg links.) The setting says why the feature isn't available: `the page compositor couldn't start.` for a missing library (the log names it), and `this build of Opencord doesn't include it.` for a missing module, or a helper that is missing or not executable.
  - **To build it:** `libwayland-dev`, `libwayland-bin` (for `wayland-scanner`), `libxkbcommon-dev`, `libepoxy-dev`, `libgbm-dev` and `libdrm-dev` (Ubuntu names). If one is missing, CMake warns and the app builds without the feature. Also `libxkbcommon-x11-dev` and `libx11-xcb-dev`: without them the app builds with the feature, but on X11 a page's keymap then comes only from the names of the keyboard's layout, so changes made with `xmodmap` or `xkbcomp` don't reach pages.
- **Written on first run:** with no packaged desktop file, the app writes `~/.local/share/applications/dev.opencord.opencord.desktop` for wherever it runs from, and rewrites it when the app moves. The GlobalShortcuts portal refuses keybinds for an app it can't find there ("App info not found"). A package's own desktop file is left alone.
- **Optional:** a compositor with ext-idle-notify-v1 (KDE, Hyprland, Sway), GNOME's Mutter, or X11, for AFK moves; without one, nobody is moved for being away.

### Flatpak

There is no Flatpak yet. When one is made, the app needs:

| Permission | For |
|---|---|
| `--socket=wayland`, `--socket=fallback-x11`, `--share=ipc` | The window |
| `--share=network` | Servers and calls |
| `--device=dri` | VA-API video encoding and decoding |
| `--filesystem=xdg-run/pipewire-0` | Direct PipeWire access: screen share sound links other apps' streams, and attenuation lowers them. The camera and screen share themselves come through portals and need nothing more |
| `--socket=pulseaudio` | Microphone and speakers through cpal |
| `--talk-name=org.freedesktop.secrets` | The identity key in the keyring |
| `--talk-name=org.gnome.Mutter.IdleMonitor` | Idle time on GNOME, for AFK moves |
| `--talk-name=org.kde.StatusNotifierWatcher` | The tray icon |

V4L2 cameras without the camera portal would need `--device=all`; the camera portal is the way inside a Flatpak.

## macOS

The release is a universal (x86_64 and arm64) `Opencord.app`, zipped, needing macOS 13 (D34).

- **Carried:** the five FFmpeg 9.0.2 LGPL dylibs (avcodec, avformat, avutil, swresample, swscale; 18 MB, universal) in `Contents/Frameworks`, with static dav1d 1.5.5 (BSD-2) in libavcodec and FFmpeg's licence as `Resources/FFMPEG-LICENSE.txt`. They decode only, for the media player; calls use VideoToolbox (D89). Built by `app/tool/macos/build_ffmpeg.sh`; the app builds with `FFMPEG_DIR` pointing at its result.

- **Usage strings** (`app/macos/Runner/Info.plist`), which macOS shows when it asks:
  - microphone: "Opencord uses your microphone in voice channels.";
  - camera: "Opencord uses your camera when you turn it on in a voice channel.";
  - other apps' sound: "Opencord records other apps' sound when you share your screen with sound."
  - Screen recording and Input Monitoring have no usage string; macOS asks with its own words when a share starts and when the first keybind is set.
- **Entitlements** (`Release.entitlements`): the app sandbox, `device.audio-input`, `device.camera`, `network.client` and `network.server` (the sandbox stops voice's UDP socket without it), read and write access to files the user picks (uploads, and Download's save panel), and to Downloads (the media viewer saves there without asking).
- **Not done:**
  - **Signing and notarization.** The release is signed ad hoc and not notarized: the first launch needs System Settings → Privacy & Security → Open Anyway, and macOS asks for every permission again after each update. A Developer ID certificate, notarization in CI and the hardened runtime fix both; that is the owner's decision (it costs an Apple Developer membership).
  - **The hardened runtime** (`ENABLE_HARDENED_RUNTIME`) is off. It goes with the Developer ID signature: under an ad hoc signature, its library validation may refuse the app's own embedded frameworks, which has to be checked on a Mac before turning it on. With it on, the same `device.audio-input` and `device.camera` entitlements serve it.

## Windows

The release is a zip of the `Release` folder (W8, D35).

- **Carried:** the five FFmpeg 9.0.2 LGPL DLLs (avcodec, avformat, avutil, swresample, swscale; 120 MB) with FFmpeg's license, and Microsoft's C++ runtime (`msvcp140.dll`, `vcruntime140.dll`, `vcruntime140_1.dll`), so no redistributable is needed.
- **Needs:** Windows 10 21H2 or newer, for everything, sharing a screen's sound included (process loopback works from build 19041).
- **Downloaded on first run, not carried:** Cisco's OpenH264 (`openh264-2.6.0-win64.dll`, under 1 MB), the video encoder used when the graphics card has none, while its switch in Voice & audio is on (D100). Cisco's patent licence covers it only when each computer downloads it from Cisco, so no build or installer may include it. Linux does the same with `libopenh264-2.6.0-linux64.8.so`.
- **Not done:**
  - **Code signing:** unsigned, so SmartScreen warns on every download (an OV or EV certificate, or Azure Trusted Signing, plus a signing step in CI).
  - **A smaller FFmpeg:** a build with only what the app uses, as Linux has, should take the download under 100 MB.
  - **A software H.264 encoder:** a PC with no GPU encoder cannot send video (D35).
