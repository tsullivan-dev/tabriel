//@ pragma IconTheme Papirus-Dark
//@ pragma Env QML_IMPORT_PATH=/home/tsu/Projects/Personal/tabriel/qml

// Alt-Tab style window switcher for the Umbriel compositor.
//
// Umbriel has no built-in switcher and does not expose focus history, so this
// stays running, records most-recently-used order from `umbriel subscribe
// windows`, and shows an overlay when asked over IPC:
//
//   qs -p <this dir> ipc call switcher next
//   qs -p <this dir> ipc call switcher prev
//
// Releasing Alt (or Enter, or a click) focuses the selection; Escape cancels.

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Widgets

ShellRoot {
    id: root

    // ---- appearance -------------------------------------------------------
    readonly property color surfaceColor: "#f51b1b21"
    readonly property color outlineColor: "#33ffffff"
    readonly property color accentColor: "#b5c4ff"
    readonly property color textColor: "#e4e1e9"
    readonly property color dimTextColor: "#a09da8"
    // Highlight for a window that is asking for attention.
    readonly property color urgentColor: "#ffb4ab"
    readonly property int cardWidth: 250
    readonly property int cardHeight: 292
    readonly property int thumbHeight: 230
    readonly property int iconSize: 56
    readonly property int maxPerRow: 6
    // grim scale factor for thumbnails, relative to the window's logical size.
    readonly property real thumbScale: 0.3

    // ---- behaviour --------------------------------------------------------
    // How long a window must hold focus before it moves to the front of the
    // recent order, so windows merely passed through do not reorder it.
    // 0 moves it at once.
    readonly property int debounceMs: 750
    // How long an overlay opened by a held Alt stays invisible, so a quick tap
    // switches windows without flashing it. 0 shows it at once.
    readonly property int openDelayMs: 150

    // ---- state ------------------------------------------------------------
    property var windowsById: ({})  // latest snapshot, id -> window object
    property var mru: []            // window ids, most recently active first
    property var entries: []        // window objects shown; frozen while open
    property int index: 0
    property bool open: false
    // Whether the open overlay is drawn yet. It is mapped, invisible, from the
    // moment it opens: only a surface with the keyboard hears Alt come up.
    property bool shown: false
    property string pendingId: ""   // focused window waiting out debounceMs
    // Window thumbnails: JPEGs captured by grim into thumbDir. thumbRevs maps a
    // window id to a counter that changes whenever its file is rewritten.
    // Empty, and thumbnails off, without a private runtime directory: window
    // contents do not belong in a shared /tmp.
    readonly property string thumbDir: {
        const runtime = Quickshell.env("XDG_RUNTIME_DIR");
        return runtime ? runtime + "/tabriel" : "";
    }
    property var thumbRevs: ({})
    property int thumbSerial: 0
    property var thumbQueue: []      // ids waiting for the running capture to end
    property var thumbTried: ({})    // ids we have attempted at least once
    property string lastActiveId: ""
    // The window with keyboard focus, or "" when none has it (empty workspace).
    // Not updated while the overlay is open, since it takes the focus itself.
    property string activeId: ""
    // App id the open list is limited to, or null for every window. Not "":
    // some windows really do report an empty app id.
    property var appScope: null
    property bool hold: false       // opened by a held Alt: releasing it commits
    property double holdCommitAt: 0 // when a held overlay last committed (ms)
    property double closeAt: 0      // when Q last closed a window (ms)
    property string outputName: ""  // output to show the overlay on
    // Optional native helper (see plugin/). Without it a quick tap can leave
    // the overlay open, because Alt may be released before we get the keyboard.
    property var modifierState: null

    onOpenChanged: {
        if (open && hold && openDelayMs > 0) {
            openDelay.restart();
        } else {
            openDelay.stop();
            shown = open;
        }
    }

    Component.onCompleted: {
        try {
            modifierState = Qt.createQmlObject("import SwitcherKeys; ModifierState {}", root);
        } catch (e) {
            console.warn("SwitcherKeys plugin not loaded; build plugin/ to fix quick taps:", e);
        }
    }

    // Commit if Alt is no longer down. Only meaningful once the overlay has
    // keyboard focus; before that the modifier state we can read is stale.
    function checkAlt() {
        if (open && hold && modifierState && box.activeFocus && !modifierState.altHeld())
            commit();
    }

    function ingest(line) {
        let msg;
        try {
            msg = JSON.parse(line);
        } catch (e) {
            return;
        }
        if (!msg || msg.event !== "windows" || !Array.isArray(msg.data))
            return;

        const byId = {};
        let activeId = "";
        for (const w of msg.data) {
            byId[w.id] = w;
            // `focused` is per-workspace; only `active` is the one real focus.
            if (w.active)
                activeId = w.id;
        }

        const known = {};
        const next = [];
        for (const id of mru) {
            if (byId[id]) {
                next.push(id);
                known[id] = true;
            }
        }
        for (const w of msg.data) {
            if (!known[w.id])
                next.push(w.id);
        }
        windowsById = byId;
        mru = next;
        // The focused window moves to the front only once it has held focus
        // for debounceMs. Focus going to no window at all (a launcher taking
        // the keyboard, an empty workspace) ends the wait early: the window
        // being left is where the user was, not one passed through.
        if (activeId === "" || next[0] === activeId) {
            if (activeId === "" && pendingId !== "")
                promote(pendingId);
            pendingId = "";
            focusDebounce.stop();
        } else if (debounceMs <= 0) {
            promote(activeId);
        } else if (pendingId !== activeId) {
            pendingId = activeId;
            focusDebounce.restart();
        }
        if (!open)
            root.activeId = activeId;
        else
            pruneEntries();

        // Keep thumbnails warm so the overlay never opens on bare icons: grab
        // a window as it loses focus (its last-seen state), and any window not
        // captured yet shortly after it appears.
        if (activeId !== "" && activeId !== lastActiveId) {
            if (lastActiveId !== "" && byId[lastActiveId])
                captureThumbs([lastActiveId]);
            lastActiveId = activeId;
        }
        for (const id of next) {
            if (!thumbTried[id]) {
                newWindowCapture.start();
                break;
            }
        }
    }

    // Move a window to the front of the recent order.
    function promote(id) {
        const at = mru.indexOf(id);
        if (at <= 0)
            return;
        const next = mru.slice();
        next.splice(at, 1);
        next.unshift(id);
        mru = next;
    }

    // Windows in MRU order; all of them when appId is null.
    function listFor(appId) {
        const list = [];
        for (const id of mru) {
            const w = windowsById[id];
            if (w && (appId === null || w.app_id === appId))
                list.push(w);
        }
        return list;
    }

    // Drop cards whose window closed while the overlay is open.
    function pruneEntries() {
        const alive = entries.filter(w => windowsById[w.id]);
        if (alive.length === entries.length)
            return;
        if (alive.length === 0) {
            cancel();
            return;
        }
        const selected = entries[index];
        const at = selected ? alive.findIndex(w => w.id === selected.id) : -1;
        entries = alive;
        index = at >= 0 ? at : Math.min(index, alive.length - 1);
    }

    // scope: "all", "app" for only the focused application's windows, or ""
    // to keep the open overlay's scope (keys pressed inside it).
    function step(direction, held, scope) {
        if (!open) {
            // Each bind press is its own process, so one sent just before Alt
            // came up can arrive after the commit. Do not let it reopen us.
            if (held && Date.now() - holdCommitAt < 60)
                return;
            // Switching away from a window counts as having used it, however
            // briefly it was focused.
            pendingId = "";
            focusDebounce.stop();
            if (activeId !== "")
                promote(activeId);
            const front = windowsById[mru[0]];
            const appId = scope === "app" && front ? front.app_id : null;
            const list = listFor(appId);
            if (list.length === 0)
                return;
            hold = held;
            entries = list;
            appScope = appId;
            captureThumbs(list.map(w => w.id));
            outputName = list[0].output || "";
            // Start on the previous window so a quick tap toggles like Alt-Tab.
            // With nothing focused, the front of the list is that window.
            const frontFocused = activeId !== "" && list[0].id === activeId;
            if (direction > 0)
                index = frontFocused ? 1 % list.length : 0;
            else
                index = list.length - 1;
            open = true;
            return;
        }

        // A second step means the user is browsing, not tapping.
        reveal();
        if (scope !== "")
            hold = held;

        // Already open with the other scope: narrow to the selected window's
        // app, or widen back to everything, keeping the selection.
        const selected = entries[index];
        const wantApp = scope === "app";
        if (scope !== "" && wantApp !== (appScope !== null) && selected) {
            const newScope = wantApp ? selected.app_id : null;
            const list = listFor(newScope);
            if (list.length > 0) {
                appScope = newScope;
                entries = list;
                index = Math.max(0, list.findIndex(w => w.id === selected.id));
            }
        }
        const n = entries.length;
        if (n === 0) {
            cancel();
            return;
        }
        index = (index + direction + n) % n;
    }

    // Home and End.
    function jump(to) {
        if (!open || entries.length === 0)
            return;
        reveal();
        index = Math.max(0, Math.min(to, entries.length - 1));
    }

    // Draw the open overlay now instead of waiting out openDelayMs.
    function reveal() {
        openDelay.stop();
        shown = open;
    }

    function cancel() {
        open = false;
    }

    function commit() {
        if (!open)
            return;
        const target = entries[index];
        if (hold)
            holdCommitAt = Date.now();
        open = false;
        if (target && windowsById[target.id]) {
            // A window chosen here is in use at once; debounceMs is for focus
            // changes made elsewhere.
            promote(target.id);
            // Focus after the overlay is gone: closing an exclusive layer makes
            // the compositor restore the old focus, which would undo ours.
            focusTimer.targetId = target.id;
            focusTimer.restart();
        }
    }

    // Ask the selected window to close and drop its card at once, so what
    // Enter or releasing Alt will focus is the same whether or not the window
    // has gone yet. An application that asks to save first keeps its window;
    // it is listed again the next time the overlay opens.
    function closeSelected() {
        const target = entries[index];
        if (!open || !shown || !target)
            return;
        // The next card slides under the selection, so a double tap or a
        // bouncing key would otherwise close a window nobody chose.
        const now = Date.now();
        if (now - closeAt < 300)
            return;
        closeAt = now;
        if (windowsById[target.id])
            Quickshell.execDetached(["umbriel", "msg", "window-close", target.id]);
        const rest = entries.filter(w => w.id !== target.id);
        if (rest.length === 0) {
            cancel();
            return;
        }
        entries = rest;
        index = Math.min(index, rest.length - 1);
    }

    // Umbriel's window ids are the ext-foreign-toplevel identifiers grim -T
    // takes. Captures run in parallel and report each id as it lands; until
    // then a card shows the previous capture, or the icon.
    function captureThumbs(idList) {
        if (thumbDir === "")
            return;
        const ids = thumbQueue.slice();
        for (const id of idList) {
            if (/^[0-9a-f]+$/.test(id) && ids.indexOf(id) < 0)
                ids.push(id);
        }
        if (thumbCapture.running) {
            thumbQueue = ids;
            return;
        }
        thumbQueue = [];
        if (ids.length === 0)
            return;
        for (const id of ids)
            thumbTried[id] = true;
        thumbCapture.command = ["sh", "-c", `
            dir=$1; scale=$2; shift 2
            mkdir -p -m 700 "$dir" || exit 1
            for id in "$@"; do
                # The timeout keeps one stalled capture from blocking the rest.
                ( timeout 3 grim -T "$id" -t jpeg -q 80 -s "$scale" "$dir/$id.tmp.jpg" 2>/dev/null \\
                    && mv -f "$dir/$id.tmp.jpg" "$dir/$id.jpg" && echo "$id" ) &
            done
            wait`, "sh", thumbDir, String(thumbScale)].concat(ids);
        thumbCapture.running = true;
    }

    function thumbFor(id) {
        const rev = thumbRevs[id];
        return rev && thumbDir !== "" ? "file://" + thumbDir + "/" + id + ".jpg?" + rev : "";
    }

    function iconFor(appId) {
        const entry = DesktopEntries.heuristicLookup(appId);
        const name = entry && entry.icon ? entry.icon : (appId || "").toLowerCase();
        return Quickshell.iconPath(name, "application-x-executable");
    }

    Timer {
        id: altCheck
        interval: 20
        onTriggered: root.checkAlt()
    }

    Timer {
        id: focusDebounce
        interval: root.debounceMs
        onTriggered: {
            root.promote(root.pendingId);
            root.pendingId = "";
        }
    }

    Timer {
        id: openDelay
        interval: root.openDelayMs
        onTriggered: root.shown = root.open
    }

    Timer {
        id: focusTimer
        property string targetId: ""
        interval: 30
        onTriggered: Quickshell.execDetached(["umbriel", "msg", "window-focus", targetId])
    }

    // ---- compositor event stream -----------------------------------------
    Process {
        id: subscription
        command: ["umbriel", "subscribe", "windows"]
        running: true
        stdout: SplitParser {
            onRead: line => root.ingest(line)
        }
        onExited: resubscribe.start()
    }

    Timer {
        id: newWindowCapture
        interval: 400
        onTriggered: root.captureThumbs(root.mru.filter(id => !root.thumbTried[id]))
    }

    Process {
        id: thumbCapture
        onExited: if (root.thumbQueue.length > 0) root.captureThumbs([])
        stdout: SplitParser {
            onRead: id => {
                const revs = Object.assign({}, root.thumbRevs);
                revs[id.trim()] = ++root.thumbSerial;
                root.thumbRevs = revs;
            }
        }
    }

    Timer {
        id: resubscribe
        interval: 1000
        onTriggered: subscription.running = true
    }

    // ---- control ----------------------------------------------------------
    IpcHandler {
        target: "switcher"

        // For Alt+Tab binds: releasing Alt commits.
        function next(): void { root.step(1, true, "all"); }
        function prev(): void { root.step(-1, true, "all"); }
        // Same, limited to the focused application's windows (Alt+`).
        function nextApp(): void { root.step(1, true, "app"); }
        function prevApp(): void { root.step(-1, true, "app"); }
        // Bind as the `release` action of the same chords. The compositor
        // consumes the Tab release, so this is how we hear about it.
        function tabUp(): void { altCheck.restart(); }
        // Stays open until Enter, a click or Escape.
        function pick(): void { root.step(1, false, "all"); }
        function alt(): string {
            return root.modifierState ? String(root.modifierState.altHeld()) : "no plugin";
        }
        function commit(): void { root.commit(); }
        function close(): void { root.cancel(); }
        function icon(appId: string): string {
            const entry = DesktopEntries.heuristicLookup(appId);
            return (entry ? entry.id + " icon=" + entry.icon : "no entry") + " -> " + root.iconFor(appId);
        }
        function state(): string {
            return JSON.stringify({
                open: root.open,
                shown: root.shown,
                index: root.index,
                mru: root.mru.map(id => {
                    const w = root.windowsById[id];
                    return w ? w.app_id + " | " + w.title : id;
                })
            });
        }
    }

    // ---- overlay ----------------------------------------------------------
    PanelWindow {
        id: panel

        visible: root.open
        color: "transparent"
        exclusionMode: ExclusionMode.Ignore
        screen: {
            for (const s of Quickshell.screens) {
                if (s.name === root.outputName)
                    return s;
            }
            return Quickshell.screens[0];
        }

        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
        WlrLayershell.namespace: "tabriel"

        implicitWidth: box.width
        implicitHeight: box.height

        Rectangle {
            id: box

            // Fit the grid to the screen: pick the column count that lets the
            // cards stay largest, shrinking them down to minCardScale. Past
            // that, the grid scrolls to keep the selected row in view.
            readonly property real minCardScale: 0.45
            readonly property real availWidth: (panel.screen ? panel.screen.width : 1920) * 0.94 - 24
            readonly property real availHeight: (panel.screen ? panel.screen.height : 1080) * 0.9 - 24
            readonly property var fit: {
                const n = Math.max(1, root.entries.length);
                const scaleFor = cols => Math.min(1,
                    availWidth / (cols * root.cardWidth),
                    availHeight / (Math.ceil(n / cols) * root.cardHeight));
                let cols = Math.min(n, root.maxPerRow);
                let scale = scaleFor(cols);
                if (scale < 1) {
                    for (let c = 1; c <= n; c++) {
                        const sc = scaleFor(c);
                        if (sc > scale + 0.001) {
                            scale = sc;
                            cols = c;
                        }
                    }
                }
                if (scale < minCardScale) {
                    scale = minCardScale;
                    cols = Math.max(1, Math.min(n, Math.floor(availWidth / (root.cardWidth * scale))));
                }
                return { columns: cols, scale: scale };
            }
            readonly property int columns: fit.columns
            readonly property int cardW: Math.round(root.cardWidth * fit.scale)
            readonly property int cardH: Math.round(root.cardHeight * fit.scale)
            // The title band keeps its height; only the thumbnail shrinks.
            readonly property int thumbH: cardH - (root.cardHeight - root.thumbHeight)
            // Rows scrolled off the top when the grid is taller than the screen.
            readonly property int visibleRows: Math.max(1, Math.floor(availHeight / cardH))
            readonly property int rows: Math.ceil(Math.max(1, root.entries.length) / columns)
            readonly property int firstRow: {
                const row = Math.floor(root.index / columns);
                return Math.max(0, Math.min(row - Math.floor(visibleRows / 2), rows - visibleRows));
            }

            width: columns * cardW + 24
            height: Math.min(rows, visibleRows) * cardH + 24
            clip: rows > visibleRows
            radius: 18
            color: root.surfaceColor
            border.width: 1
            border.color: root.outlineColor
            opacity: root.shown ? 1 : 0

            focus: true
            onActiveFocusChanged: if (activeFocus) altCheck.restart()
            Keys.onPressed: event => {
                switch (event.key) {
                case Qt.Key_Tab:
                    root.step(event.modifiers & Qt.ShiftModifier ? -1 : 1, root.hold, "");
                    break;
                case Qt.Key_Backtab:
                case Qt.Key_Left:
                case Qt.Key_Up:
                    root.step(-1, root.hold, "");
                    break;
                case Qt.Key_Right:
                case Qt.Key_Down:
                    root.step(1, root.hold, "");
                    break;
                case Qt.Key_Home:
                    root.jump(0);
                    break;
                case Qt.Key_End:
                    root.jump(root.entries.length - 1);
                    break;
                case Qt.Key_Return:
                case Qt.Key_Enter:
                case Qt.Key_Space:
                    root.commit();
                    break;
                case Qt.Key_Q:
                    // Only with Alt down: the overlay can be open without
                    // the user meaning to type into it, and a stray "q"
                    // must not close a window.
                    if (!(event.modifiers & Qt.AltModifier))
                        return;
                    // Not on key repeat: holding Q must not close one
                    // window after another.
                    if (!event.isAutoRepeat)
                        root.closeSelected();
                    break;
                case Qt.Key_Escape:
                    root.cancel();
                    break;
                default:
                    return;
                }
                event.accepted = true;
            }
            Keys.onReleased: event => {
                // With Shift held, xkb reports the Alt key as Meta.
                // Only a held overlay confirms on release; `pick` stays open.
                if (root.hold && (event.key === Qt.Key_Alt || event.key === Qt.Key_Meta || event.key === Qt.Key_AltGr)) {
                    root.commit();
                    event.accepted = true;
                }
            }

            Flow {
                id: flow
                x: 12
                y: 12 - box.firstRow * box.cardH
                width: box.columns * box.cardW

                Repeater {
                    model: root.entries

                    Rectangle {
                        id: card

                        required property var modelData
                        required property int index
                        readonly property bool selected: index === root.index
                        // Read live: entries is the snapshot from opening.
                        readonly property bool urgent: {
                            const w = root.windowsById[modelData.id];
                            return !!(w && w.urgent);
                        }
                        readonly property color tint: urgent ? root.urgentColor : root.accentColor

                        width: box.cardW
                        height: box.cardH
                        radius: 12
                        color: selected ? Qt.alpha(tint, 0.18) : urgent ? Qt.alpha(tint, 0.08) : "transparent"
                        border.width: selected ? 2 : urgent ? 1 : 0
                        border.color: selected ? tint : Qt.alpha(tint, 0.5)

                        Item {
                            id: thumbArea
                            x: 10
                            y: 10
                            width: parent.width - 20
                            height: box.thumbH

                            Image {
                                id: thumb
                                anchors.fill: parent
                                fillMode: Image.PreserveAspectFit
                                // Synchronous: the card is complete in its first
                                // frame, and a refreshed capture swaps in one frame.
                                asynchronous: false
                                cache: false
                                smooth: true
                                mipmap: true
                                source: root.thumbFor(card.modelData.id)
                            }

                            // Shown alone until a thumbnail exists, then as a badge.
                            IconImage {
                                readonly property bool badge: thumb.status === Image.Ready
                                implicitSize: Math.round((badge ? 28 : root.iconSize) * Math.max(0.7, box.fit.scale))
                                x: badge ? thumbArea.width - width : (thumbArea.width - width) / 2
                                y: badge ? thumbArea.height - height : (thumbArea.height - height) / 2
                                source: root.iconFor(card.modelData.app_id)
                            }
                        }

                        Text {
                            anchors.top: thumbArea.bottom
                            anchors.topMargin: 8
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.leftMargin: 10
                            anchors.rightMargin: 10
                            horizontalAlignment: Text.AlignHCenter
                            wrapMode: Text.Wrap
                            maximumLineCount: 2
                            elide: Text.ElideRight
                            font.pixelSize: box.fit.scale < 0.75 ? 11 : 13
                            // Titles come from other programs; never parse them as markup.
                            textFormat: Text.PlainText
                            color: card.selected ? root.textColor : root.dimTextColor
                            text: card.modelData.title || card.modelData.app_id
                        }

                        MouseArea {
                            anchors.fill: parent
                            enabled: root.shown
                            onClicked: {
                                root.index = card.index;
                                root.commit();
                            }
                        }
                    }
                }
            }
        }
    }
}
