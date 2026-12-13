# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

tabriel is an Alt-Tab window switcher for the Umbriel Wayland compositor: a standalone Quickshell config (`shell.qml`, all of the logic and UI) plus a small C++ QML plugin (`plugin/`) that reads the live Alt state. See `README.md` for install steps, the Umbriel keybind block and the IPC table.

## Commands

There are no tests and no linter. Changes are checked by running the shell under Umbriel.

```sh
# Build the helper plugin (output lands in ./qml/SwitcherKeys, which is gitignored)
cmake -S plugin -B plugin/build -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build plugin/build

# Start it detached
qs -p /path/to/tabriel -d

# Inspect it
qs -p /path/to/tabriel log
qs -p /path/to/tabriel ipc call switcher state        # open, index, MRU list
qs -p /path/to/tabriel ipc call switcher alt          # live Alt state, or "no plugin"
qs -p /path/to/tabriel ipc call switcher icon <app_id>
qs -p /path/to/tabriel ipc call switcher pick         # open without holding Alt
qs list --all                                         # is it running?
```

A running instance reloads `shell.qml` when it is saved, but a second save that lands while a reload is in progress can be missed, leaving half of a change running. After several quick edits, save once more and confirm the behaviour, not just "Configuration Loaded" in the log.

`pick` is the way to open the overlay from a terminal: `next`/`prev` open in hold mode, which commits as soon as Alt is seen not held.

## How the pieces connect

- `plugin/CMakeLists.txt` builds the `SwitcherKeys` QML module into `../qml/SwitcherKeys`. Line 2 of `shell.qml` (`//@ pragma Env QML_IMPORT_PATH=...`) puts that directory on the import path with a hardcoded absolute path to the checkout, so it has to match where the repo lives.
- The plugin is loaded with `Qt.createQmlObject("import SwitcherKeys; ...")` inside a try/catch, not a top-level import, so the shell still starts without it. Everything that uses `modifierState` must tolerate `null`. A Qt upgrade can require rebuilding the plugin.
- The `IpcHandler` function names (`target: "switcher"`) are the public interface. Users copy them into their Umbriel config from the README's keybind block, and the README's IPC table lists them; change all three together.
- Outside programs: `umbriel subscribe windows` (JSON lines, the only source of window state), `umbriel msg window-focus <id>`, and `grim -T <id>` for thumbnails. Umbriel's window ids are the ext-foreign-toplevel identifiers that `grim -T` takes.

## State model in `shell.qml`

- **MRU order** is built locally in `ingest()` from each `windows` snapshot, because Umbriel does not expose focus history. A window's `active` field is the one real keyboard focus; `focused` is per-workspace and must not be used for this.
- **Promotion to the front is debounced** (`debounceMs`, `pendingId`, `focusDebounce`): a focus change made outside tabriel reorders the list only after the window has held focus that long. Three cases skip the wait and call `promote()` directly: the active window when the overlay opens, the target in `commit()`, and the pending window when focus goes to no window at all (a launcher's keyboard grab, an empty workspace). Without those, quick repeated taps would not toggle between two windows. So `mru[0]` is not always the focused window; use `activeId` for that.
- **`open` vs. `shown`:** in hold mode the overlay is mapped at once but drawn (`shown`, the box's opacity) only after `openDelayMs`, so a quick tap does not flash it. It must be mapped from the start: only a surface with keyboard focus hears Alt come up. Anything that acts on what the user sees (Alt+Q, clicks) checks `shown`; a second step, Home or End calls `reveal()`.
- **While the overlay is open** it holds exclusive keyboard focus, so no window is `active`: `activeId` is not updated and the MRU order is kept. `entries` is frozen at open; cards are only removed, by `pruneEntries` when a window closes and by `closeSelected` at once on Alt+Q.
- **`appScope`** is `null` for "all windows", never `""`, because some windows really report an empty app id.
- **Hold mode vs. `pick`:** `hold` is true when opened by a held-Alt bind, and only then does releasing Alt commit.
- **Detecting the Alt release** has three paths, all needed:
  - `Keys.onReleased` on the overlay, for a release after it has focus. With Shift held, xkb reports Alt as `Key_Meta`.
  - `checkAlt()` via the `altCheck` timer when the overlay gains focus, for a release that happened before it had the keyboard. This is the path that needs the plugin; the modifier state is stale until `box.activeFocus`.
  - The `tabUp` IPC call, bound as the `release` action of the chords, because the compositor consumes the Tab release.
- **Late bind presses:** each bind press is a separate `qs ipc` process, so one can arrive after the commit. `holdCommitAt` and the 60 ms check in `step()` stop it reopening the overlay.
- **Focusing on commit** goes through `focusTimer` after the overlay closes: closing an exclusive layer makes the compositor restore the old focus, which would undo an immediate `window-focus`.

## Thumbnails

Stills, not live. A window is captured when it loses focus and shortly after it first appears, and all listed windows are refreshed on open. One `sh` process runs the captures in parallel and prints each id as its file lands; `thumbRevs` bumps a per-id counter used as a cache-busting query string. Requests made while a capture runs are queued in `thumbQueue`.

Keep these properties when touching this code:

- Ids are checked against `^[0-9a-f]+$` before being passed to the shell and used in file names.
- Thumbnails live only under `$XDG_RUNTIME_DIR/tabriel` (mode 700) and are disabled when that variable is unset; window contents must not go to a shared `/tmp`.
- Window titles are rendered with `Text.PlainText`, since they come from other programs.
