# tabriel

An Alt-Tab window switcher for the [Umbriel](https://github.com/noctalia-dev/umbriel)
compositor.

Umbriel has no built-in switcher; it leaves that to the Noctalia shell. tabriel is a
standalone [Quickshell](https://quickshell.org) overlay that works with any shell, or
none. It shows window thumbnails in most-recently-used order and can limit the list to
the focused application.

![Stepping through windows with Alt+Tab, then releasing Alt to switch](docs/switcher.gif)

The key labels at the bottom of the recordings are not part of tabriel.

## Features

**One application's windows.** Alt+` lists only the focused application's windows.

![Alt+` stepping through three terminal windows](docs/same-app.gif)

**Close from the switcher.** Alt+Q closes the selected window and the list stays open.

![Closing two windows with Alt+Q](docs/close.gif)

**Quick tap.** Tap Alt+Tab to jump between the last two windows without the overlay
appearing.

![Toggling between two windows with quick taps](docs/quick-tap.gif)

## Requirements

- Umbriel
- Quickshell 0.3 or newer
- grim 1.5 or newer (for thumbnails)
- CMake, Ninja, a C++ compiler and Qt 6 development files (to build the helper plugin)

## Install

Build the helper plugin:

```sh
cmake -S plugin -B plugin/build -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build plugin/build
```

Set the `QML_IMPORT_PATH` line at the top of `shell.qml` to this checkout's `qml`
directory, then add the following to `~/.config/umbriel/config.toml`, with
`/path/to/tabriel` replaced by the absolute path of this checkout:

```toml
[general]
autostart = ["qs -p /path/to/tabriel"]

[keybinds]
"Alt+Tab" = { action = "spawn qs -p /path/to/tabriel ipc call switcher next", release = "spawn qs -p /path/to/tabriel ipc call switcher tabUp" }
"Alt+Shift+Tab" = { action = "spawn qs -p /path/to/tabriel ipc call switcher prev", release = "spawn qs -p /path/to/tabriel ipc call switcher tabUp" }
"Alt+Grave" = { action = "spawn qs -p /path/to/tabriel ipc call switcher nextApp", release = "spawn qs -p /path/to/tabriel ipc call switcher tabUp" }
"Alt+Shift+Grave" = { action = "spawn qs -p /path/to/tabriel ipc call switcher prevApp", release = "spawn qs -p /path/to/tabriel ipc call switcher tabUp" }
```

Start it now with `qs -p /path/to/tabriel -d`, or log in again.

## Keys

| Key | Action |
|---|---|
| Alt+Tab / Alt+Shift+Tab | Open, then step forward / back through all windows |
| Alt+` / Alt+Shift+` | The same, only the focused application's windows |
| Release Alt, Enter, Space, click | Focus the selected window |
| Arrows | Step while open |
| Home / End | Select the first / last window |
| Alt+Q | Close the selected window; the overlay stays open |
| Escape | Cancel |

A quick tap of Alt+Tab jumps straight to the previous window, without showing the
overlay. Pressing Alt+` while the overlay is open narrows it to the selected window's
application; Alt+Tab widens it back. A window asking for attention is outlined in red.

## IPC

Everything goes through `qs -p /path/to/tabriel ipc call switcher <function>`:

| Function | Purpose |
|---|---|
| `next`, `prev` | Open or step; releasing Alt confirms |
| `nextApp`, `prevApp` | The same, limited to the focused application |
| `pick` | Open and stay open until Enter, a click or Escape |
| `tabUp` | Re-check whether Alt is still held (the binds' `release` action) |
| `commit`, `close` | Confirm or cancel |
| `state`, `alt`, `icon <app_id>` | Debugging |

## How it works

- **Window order:** Umbriel does not expose focus history, so tabriel stays running and
  builds it from `umbriel subscribe windows`. The order starts empty at each login.
  A window focused some other way moves to the front only after holding focus for
  750 ms, so windows you pass through on the way elsewhere do not reorder the list.
- **Quick taps:** the overlay stays invisible for its first 150 ms, and a second step
  shows it at once. Both delays are `debounceMs` and `openDelayMs` at the top of
  `shell.qml`; 0 turns either off.
- **Thumbnails:** stills taken with `grim -T <window id>`. Each window is captured when
  it appears and when it loses focus, so the overlay opens with thumbnails in place, and
  all of them are refreshed on open. They are not live.
- **Helper plugin:** QML only reports modifiers on key events, so the overlay cannot see
  an Alt release that happens before it has keyboard focus. `plugin/` is a small QML
  module that reads the live modifier state. Without it, quick taps can leave the
  overlay open.

## Troubleshooting

- **Overlay stays open after a quick tap:** the plugin did not load. Rebuild it (a Qt
  upgrade can require this) and check `qs -p /path/to/tabriel log`.
- **Generic icons:** the icon theme is pinned with `//@ pragma IconTheme` at the top of
  `shell.qml`; change it to a theme you have installed.
- **Nothing happens on Alt+Tab:** check tabriel is running with `qs list --all`. The
  `-p` in the binds is required when another Quickshell shell is running.

## License

[MIT](LICENSE)
