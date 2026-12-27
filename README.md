# HarmonyOS GUI host

The OpenROAD GUI is a Qt 5 (raster) application.  HarmonyOS PC does not let a
shell process create native windows (no `/dev/fb0`, no DRM master, no X11 or
Wayland, and windows belong to abilities), so the GUI is displayed by a small
ArkUI ability that owns a real window and renders pixels streamed from
`openroad`.

```
┌──────────────────────────┐   TCP 127.0.0.1:45678   ┌───────────────────────────┐
│ openroad (shell process) │ ──────────────────────> │ OpenROADViewer (hap)      │
│  Qt5 + "ohos" QPA plugin │ <────────────────────── │  ArkUI window + PixelMap  │
└──────────────────────────┘   input (mouse/key/wheel) └──────────────────────────┘
```

* `qpa-ohos/` – the Qt platform plugin `libqohos.so`.  It connects to the
  viewer, reports the window size, renders the backing store into the viewer as
  dirty rectangles, and injects the viewer's mouse/keyboard/wheel events into
  Qt as window system events.  Popups (menus, dialogs) are offset by their
  window position and composited into the same framebuffer.
* `OpenROADViewer/` – the ability (`com.openroad.viewer`).  It listens on
  loopback, keeps a `PixelMap` the size of the OpenROAD screen, applies the
  received rectangles with `writePixelsFromAreaSync`, and forwards input.  A
  full-screen, header-less window is used.

## Wire protocol

Every message is `[u8 type][u32 little-endian payload length][payload]`.

| Type | Direction | Payload |
| ---- | --------- | ------- |
| `H`  | viewer → openroad | `u32 pxW, u32 pxH, u32 vpW, u32 vpH` – window size in pixels and vp; resent on resize |
| `F`  | openroad → viewer | `u32 screenW, u32 screenH, u16 x, u16 y, u16 w, u16 h` + `w*h*4` BGRA pixels |
| `M`  | viewer → openroad | `i16 x, i16 y` |
| `B`  | viewer → openroad | `u8 button (1 left, 2 right, 3 middle), u8 pressed, i16 x, i16 y` |
| `W`  | viewer → openroad | `i16 dx, i16 dy` (wheel steps) |
| `G`  | viewer → openroad | `u8 phase (0 begin, 1 update, 2 end), i16 x, i16 y, f32 scale` – pinch at (x, y) in vp; `scale` is the distance ratio since the previous event |
| `K`  | viewer → openroad | `u16 ohosKeyCode, u8 pressed, u8 mods (1 shift, 2 ctrl, 4 alt, 8 meta), u32 codepoint` |
| `C`  | viewer → openroad | empty – window closed, quit |

Pointer coordinates and sizes are in vp; the plugin scales them by
`px / vp`.  A two-finger pinch on the touchscreen, and a pinch on the
touchpad (`AxisEvent.getPinchAxisScaleValue()`), become `G` messages, which
the plugin turns into Qt zoom native gestures -- the layout view zooms around
the fingers.  Two-finger scrolling on the touchpad stays a `W` wheel message.
A VNC client can only send pointer input, so pinch is a viewer-only feature.

## Build

Run these targets from the OpenRoadStudio repository root.  The
OpenROAD-flow-scripts upstream repository is checked out as the
`third_party/OpenROAD-flow-scripts` submodule; the local patches under
`patches/` are applied automatically by the Makefile before building.

```sh
make ohos-qpa        # build + install libqohos.so into QT5_PREFIX
make ohos-viewer     # build the hap (needs devecocli on PATH)
```

`make ohos` builds both.  Then reinstall OpenROAD if the GUI sources changed
(`make openroad`).

## Install and run the viewer

The hap must be installed on the same machine.  hdc requires the local target,
which means developer options → wireless debugging:

1. Settings → System → Developer options → Wireless debugging (On).  Note the
   port shown there.
2. `make ohos-signature` once (runs `devecocli signature generate`; needs
   `devecocli auth login`), then `devecocli run --device local` from
   `ohos/OpenROADViewer`
   (or `hdc tconn 127.0.0.1:<port>` first and `devecocli run --skip-build`).

The native OpenROADViewer window is the default display channel on
HarmonyOS.  Start `openroad -gui` (or `make gui`) and it launches the viewer
ability when nothing is listening on the viewer port.  Set
`OPENROAD_USE_VIEWER=0` to use VNC instead: the GUI then runs as a VNC server
on the first free port from 5900.

## Environment variables

| Variable | Meaning |
| -------- | ------- |
| `OPENROAD_VIEWER_PORT` | loopback port used by the viewer (default `45678`) |
| `OPENROAD_VIEWER_BUNDLE` / `OPENROAD_VIEWER_ABILITY` | ability launched on startup |
| `OPENROAD_USE_VIEWER` | set to `0` to use VNC instead of the native viewer (default: native viewer) |
| `OPENROAD_VNC_VIEWER_BUNDLE` / `OPENROAD_VNC_VIEWER_ABILITY` | VNC viewer app launched together with the VNC server (`--ps host 127.0.0.1 --ps port <port>`) |
| `OPENROAD_GUI_SIZE` | VNC framebuffer size, `WIDTHxHEIGHT` (default `3120x2080`) |
| `QT_QPA_PLATFORM` | bypass all of the above (e.g. `ohos`, `vnc:size=...:port=...`) |
| `OPENROAD_VIEWER_FPS` | frame rate sent to the viewer (default `30`) |
| `OPENROAD_VIEWER_DEBUG` | set to `1` to show an on-screen HUD with the input the viewer receives (touch/mouse counts); useful when clicks seem to be ignored |
| `OPENROAD_CURSOR_SIZE` | mouse cursor size in pixels on VNC (default: screen height / 48, clamped to 24–64) |
| `OPENROAD_GUI_SCALE` | UI scale factor: on VNC it follows the framebuffer height (`height / 1400`, snapped to 1/4 steps and clamped to 1–2, so a 3120x2080 frame gets 1.5, ignored when `QT_SCALE_FACTOR` is set); in the viewer it defaults to `1.5` so menu bar and toolbar rows are finger sized |
| `OPENROAD_DOCK_WIDTH` | width of the left/right dock panels in vp (default `300`; drag the separator to change it) |
| `OPENROAD_QPA_DEBUG` | print incoming message types from the plugin |

## Workbench: editor, files and GUI tabs

The viewer is also a small, self-contained workbench.  Tabs hold the OpenROAD
GUI and text files, and every tab is built only while it is visible.

```
┌──────────────── OpenROADViewer ────────────────┐
│ tabs: OpenROAD | main.tcl | default-build.mk   │
│ ┌ explorer ┐ ┌────────── pane ─────────┐       │
│ │ workspace│ │ editor / GUI surface    │       │
│ │ history  │ │                         │       │
│ └──────────┘ └─────────────────────────┘       │
└────────────────────────────────────────────────┘
```

Everything runs inside the hap: there is no daemon to start.  The app sandbox
is the default workspace (a `welcome.txt` is created on first launch), and the
Explorer's **Open file...** / **Open folder...** actions use the system file
picker for files outside the sandbox.  Picker URIs are persisted on a
best-effort basis so recent entries keep working after a restart; if the grant
is gone, the app asks you to pick the file again.

The GUI tab still arrives over loopback: start `openroad -gui` (or `make gui`)
on the same machine and the app shows its window.  Editor/file actions do not
need an OpenROAD session.

Optional launch parameters (`aa start -b com.openroad.viewer -a
EntryAbility --ps ...`):

| Parameter | Meaning |
| --------- | ------- |
| `port` | viewer port to listen on (the GUI "just works" one, default `45678`) |
| `path` | open this file at startup (must be inside the sandbox or a picker URI) |
| `debug` | `1` to draw the input HUD on the GUI |

### Editor

* File tree on the left (path bar to jump into the sandbox), history tab with
  recent files and folders; both are stored in preferences and survive a
  restart.
* Editor: `TextArea`, `Ctrl+S` to save, unsaved tabs show a dot and ask before
  closing.  Files over 2 MB open read-only (first 5000 lines), over 8 MB are
  refused.  Sandbox saves are atomic and refuse to overwrite a file that
  changed on disk; the dialog offers to force it.
* Terminal: the bottom panel runs a **real interactive shell on a pty**,
  in-process (`liborpty.so`: `posix_openpt` + `fork` + `exec`), the same
  approach OHCodium/MKCode use.  It prefers `zsh -l -i` (which sources
  `~/.zshrc`, so the user's PATH is picked up) and falls back to the HarmonyOS
  system shell (`/system/bin/sh`, mksh); the pty output is parsed by
  the Rust screen model in `liborsterm.so`.  New terminals start in the
  explorer's current folder (a picker grant is inherited by the shell).  Keys
  are sent as raw pty input (physical keyboard); there is no text field, so
  IME composition is not supported.

## Performance notes

* The GUI is rendered at the display resolution and scaled by the device pixel
  ratio: the layout is laid out for the window size (logical units) and painted
  at the surface resolution, so text and wires are sharp without the UI
  shrinking on a dense display.
* Repaints are coalesced: the plugin composits all windows into one screen
  image and, at `OPENROAD_VIEWER_FPS` (30 by default), sends only the rows that
  differ from what the viewer already has.
* The viewer blits each damaged rectangle straight into the XComponent surface
  buffer (`liborrender.so`, one `memcpy` per row) and flushes once per batch:
  no `PixelMap` rebuild, no per-tile texture upload, no ArkUI layout work.
* Pixel data is parsed from the socket buffer in place (no per-frame copies).
* At most one snapshot is in flight: while the socket still holds a previous
  snapshot the plugin keeps accumulating the dirty region instead of queueing
  stale pixels, so clicks are not displayed a frame behind.
* Mouse-move events are throttled to ~60 Hz on the viewer side.
* Only the visible tab is built.  A hidden terminal keeps its Rust screen
  model (1000 lines, ~2 MB) but no widgets; a hidden GUI keeps only its socket.
* Terminal output is parsed in Rust and rendered per visible line, with no
  whole-buffer copies into ArkTS.
* Nothing polls: the app reconnects to the daemon with a backoff and otherwise
  sleeps until a socket, a shell or a keystroke arrives.

## Limitations

* Software rendering: the GUI is memcpy'd into an `XComponent` surface buffer
  (GPU composited by the system, not drawn by OpenGL).  Fine for the raster
  GUI, but the 3D viewer needs OpenGL and is disabled (`-GPU` build).
* Fonts come from `QT_QPA_FONTDIR` (default `/system/fonts`).
* Key mapping covers modifiers, arrows, Tab/Enter/Esc/Backspace/Delete,
  Home/End, Page Up/Down, F1–F12; other keys are delivered as text.
* Closing the viewer window quits `openroad -gui`.
* The workbench is self-contained: files come from the app sandbox or the
  system file picker, so arbitrary paths (such as a project checkout in the
  home directory) have to be selected once with **Open file/folder...**.
* The terminal is a login shell on a pty inside the hap: it can only see what
  the app can see (the sandbox and directions the user picked), and it takes
  physical-keyboard input only (no IME candidate window).
* No syntax highlighting and no LSP yet.
