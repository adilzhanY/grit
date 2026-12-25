pragma ComponentBehavior: Bound
import qs
import qs.services
import qs.services.grit
import qs.modules.common
import qs.modules.mac
import qs.modules.ii.dock
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland
import "../../../services/grit/GritReadings.js" as Readings

/**
 * Grit life-tracker panel: a Mac window that floats at the left edge, from
 * under the menu bar to the bottom. It slides in from the edge and goes back
 * faster; Ctrl+P pins it and keeps the space free. The compositor animation is
 * off for "quickshell:grit" (no_anim), the reveal is drawn here.
 */
Scope {
    id: root

    // Touch the background services so they run from shell start even if the
    // panel is never opened: sync keeps polling, the focus alarm can fire, and
    // the nav ranking is read off disk before anything asks it to sort.
    Component.onCompleted: {
        GritSync.everSynced;
        GritFocusAlarm.armed;
        GritSubsAlarm.armed;
        GritActivityPush.armed;
        GritFx.stale; // fetch rates now, so the first conversion is not on a cold cache
        GritNavUsage.loaded;
        GritKeys.mode; // instantiate, so the gritKeys IPC target exists
    }

    // Kept here so they outlive the window, which is made fresh per opening
    property bool pin: false
    function togglePin() {
        root.pin = !root.pin;
    }

    // A drawn window is one layer: its edges and columns must land on whole
    // device pixels at 1.25 too, or its text turns soft. 4 is that grid
    function snap(v) {
        return Math.round(v / 4) * 4;
    }
    readonly property real gap: snap(Mac.panelGap)
    readonly property real top: snap(Mac.menuBar) + gap
    // Clear of the Dock, like the left sidebar
    readonly property real left: gap + (DockMetrics.place === "left" ? snap(DockMetrics.zone) : 0)
    readonly property real bottom: gap + (DockMetrics.place === "bottom" ? snap(DockMetrics.zone) : 0)
    readonly property real panelW: snap(UiScale.px(640))

    // Where and whether to show, decided before the window exists. A fresh
    // window is made for every opening, on the monitor under the cursor.
    property var targetScreen: null
    property bool wanted: false

    Connections {
        target: GlobalStates
        function onGritOpenChanged() {
            if (GlobalStates.gritOpen) {
                cursorQuery.running = true;
            } else {
                cursorQuery.running = false;
                root.wanted = false; // the window plays its exit, then unloads
            }
        }
    }
    Process {
        id: cursorQuery
        command: ["hyprctl", "cursorpos", "-j"]
        stdout: StdioCollector {
            onStreamFinished: {
                let sc = null;
                try {
                    const pos = JSON.parse(text);
                    sc = Quickshell.screens.find(s => pos.x >= s.x && pos.x < s.x + s.width && pos.y >= s.y && pos.y < s.y + s.height) ?? null;
                } catch (e) {}
                root.show(sc);
            }
        }
        onExited: code => { if (code !== 0) root.show(null); }
    }
    function show(sc) {
        if (!GlobalStates.gritOpen)
            return;
        const next = sc ?? root.targetScreen ?? Quickshell.screens[0] ?? null;
        if (gritLoader.active && next !== root.targetScreen)
            gritLoader.active = false;
        root.targetScreen = next;
        root.wanted = true;
        gritLoader.active = true;
    }

    Loader {
        id: gritLoader
        active: false

        sourceComponent: PanelWindow {
            id: panelWindow

            screen: root.targetScreen
            visible: true

            // Starts false so the entrance animates on load; a deferred binding
            // then makes it follow `wanted`, and the exit plays out before unload
            property bool shown: false
            Component.onCompleted: {
                if (!root.pin)
                    GlobalFocusGrab.addDismissable(panelWindow);
                Qt.callLater(() => {
                    panelWindow.shown = Qt.binding(() => root.wanted);
                    if (!root.wanted)
                        unloadTimer.restart();
                });
            }
            Component.onDestruction: GlobalFocusGrab.removeDismissable(panelWindow)
            onShownChanged: shown ? unloadTimer.stop() : unloadTimer.restart()
            // Pinned, a click on the desktop leaves it open
            Connections {
                target: root
                function onPinChanged() {
                    if (root.pin)
                        GlobalFocusGrab.removeDismissable(panelWindow);
                    else
                        GlobalFocusGrab.addDismissable(panelWindow);
                }
            }
            Timer {
                id: unloadTimer
                interval: Mac.normal + 60 // just past the exit animation
                onTriggered: gritLoader.active = false
            }

            function hide() {
                GlobalStates.gritOpen = false;
            }

            // The glass is a still of the screen, so nothing shows before it is
            // taken. Pinned, the windows behind move away: the wallpaper then
            readonly property bool ready: root.pin ? wall.ready : still.ready
            property real reveal: shown && ready ? 1 : 0
            Behavior on reveal {
                NumberAnimation { duration: panelWindow.shown ? Mac.slow : Mac.glide; easing.type: panelWindow.shown ? Easing.OutCubic : Easing.InCubic }
            }

            exclusionMode: ExclusionMode.Ignore
            exclusiveZone: 0
            implicitWidth: root.left + root.panelW + Mac.pt(60) // room for the shadow
            WlrLayershell.namespace: "quickshell:grit"
            WlrLayershell.keyboardFocus: GlobalStates.gritOpen ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.None
            color: "transparent"

            anchors {
                top: true
                left: true
                bottom: true
            }

            mask: Region {
                item: holder
            }

            Connections {
                target: GlobalFocusGrab
                function onDismissed() {
                    panelWindow.hide();
                }
            }

            ScreenBackdrop { id: still; screen: panelWindow.screen }
            WallpaperBackdrop { id: wall; screen: panelWindow.screen }

            Item { // never moves, so it can be the input mask
                id: holder
                x: root.left
                y: root.top
                width: root.panelW
                height: Math.floor((parent.height - root.top - root.bottom) / 4) * 4

                Item {
                    id: gritBackground
                    width: parent.width
                    height: parent.height
                    x: Math.round(-(1 - panelWindow.reveal) * (width + root.left))
                    visible: panelWindow.reveal > 0

                    focus: GlobalStates.gritOpen

                    // INSERT is any text editor holding active focus. Duck-typed on
                    // cursorPosition, which every TextInput/TextEdit/TextField has,
                    // so new fields are covered without registration.
                    readonly property Item panelFocusItem: Window.activeFocusItem
                    Binding {
                        target: GritKeys
                        property: "insertActive"
                        value: !!(gritBackground.panelFocusItem
                            && gritBackground.panelFocusItem.cursorPosition !== undefined)
                    }

                    // The vim layer gets first refusal; an unconsumed Escape keeps
                    // its old meaning and closes the panel. Escape in INSERT only
                    // leaves the field (fields with their own Escape handling, like
                    // the card title editors, never let the event bubble this far).
                    Keys.onPressed: event => {
                        if (event.key === Qt.Key_Escape && GritKeys.insertActive) {
                            gritBackground.forceActiveFocus();
                            event.accepted = true;
                            return;
                        }
                        // Ctrl+P pins
                        if (event.key === Qt.Key_P && (event.modifiers & Qt.ControlModifier)) {
                            root.togglePin();
                            event.accepted = true;
                            return;
                        }
                        if (GritKeys.handleKey(event.key, event.text)) {
                            event.accepted = true;
                            return;
                        }
                        if (event.key === Qt.Key_Escape) {
                            panelWindow.hide();
                            event.accepted = true;
                        }
                    }

                    GritContent {
                        anchors.fill: parent
                        backdrop: root.pin ? wall : still
                        pinned: root.pin
                        onPinToggled: root.togglePin()
                        onCloseRequested: panelWindow.hide()
                    }
                }
            }
        }
    }

    // Pinned: the space is kept free, windows tile beside the panel
    PanelWindow {
        visible: root.pin && GlobalStates.gritOpen
        screen: root.targetScreen
        exclusiveZone: root.gap + root.panelW
        implicitWidth: 1
        color: "transparent"
        mask: Region {}
        WlrLayershell.namespace: "quickshell:gritReserve"
        anchors {
            top: true
            left: true
            bottom: true
        }
    }

    IpcHandler {
        target: "grit"

        function toggle(): void {
            GlobalStates.gritOpen = !GlobalStates.gritOpen;
        }
        function open(): void {
            GlobalStates.gritOpen = true;
        }
        function close(): void {
            GlobalStates.gritOpen = false;
        }
        function view(name: string): void {
            GlobalStates.gritView = name;
            GlobalStates.gritOpen = true;
        }
        // Open the reading overlay for whatever text a title maps to
        function read(title: string): string {
            const reading = Readings.readingFor(title);
            if (!reading)
                return "unknown";
            GritRead.open(reading);
            return "ok";
        }
        function closeRead(): void {
            GritRead.close();
        }
        function startFocus(focusMin: int, restMin: int): void {
            GritStore.startFocus(focusMin, restMin);
            GritSounds.play("focusStart");
        }

        // ---- Loy voice assistant -------------------------------------
        // Loy reads db.json directly for everything else, but a focus
        // session is live in-memory state, so it has to go through here.

        // The focus task names, so Loy can match what was spoken against
        // what actually exists instead of guessing.
        function focusTasks(): string {
            return JSON.stringify(GritStore.settings.focusTasks ?? []);
        }

        // Start a session on a NAMED focus task. Returns a status string
        // rather than failing silently, because Loy has to say out loud
        // what happened: "unknown" is what triggers the offer to create it.
        function startFocusTask(label: string, focusMin: int, restMin: int): string {
            const tasks = GritStore.settings.focusTasks ?? [];
            const found = tasks.find(t => t.toLowerCase() === String(label).toLowerCase());
            if (!found)
                return "unknown";
            if (GritStore.activeFocus)
                return "busy";
            GritStore.startFocus(focusMin, restMin, found);
            GritSounds.play("focusStart");
            // Point the panel at Focus for when it IS opened, but do not open
            // it: a session started by voice is reported by Loy's own notch,
            // and throwing a full-width panel over the screen is not what
            // "start a timer" should do to whatever you were looking at.
            GlobalStates.gritView = "focus";
            return "ok:" + found;
        }

        function addFocusTask(name: string): string {
            GritStore.addFocusTask(name);
            return "ok";
        }

        function removeFocusTask(name: string): string {
            GritStore.removeFocusTask(name);
            return "ok";
        }

        // Whether something is already running, so Loy does not stomp a
        // session that is halfway through.
        function focusStatus(): string {
            const a = GritStore.activeFocus;
            if (!a)
                return "idle";
            return JSON.stringify({
                label: a.label ?? "",
                phase: a.phase,
                focusMin: a.focusMin,
                restMin: a.restMin,
                startedAt: a.startedAt,
                // null while running. Loy freezes its countdown on this
                // rather than guessing, so a pause from the panel and a
                // pause by voice look identical in the notch.
                pausedAt: a.pausedAt ?? null
            });
        }

        // Returns what actually happened, so Loy can say "already paused"
        // instead of claiming it did something it did not.
        function pauseFocus(): string {
            const a = GritStore.activeFocus;
            if (!a)
                return "idle";
            if (a.pausedAt)
                return "already";
            GritStore.pauseFocus();
            return "ok";
        }

        function resumeFocus(): string {
            const a = GritStore.activeFocus;
            if (!a)
                return "idle";
            if (!a.pausedAt)
                return "already";
            GritStore.resumeFocus();
            return "ok";
        }
        function cancelFocus(): void {
            GritStore.cancelFocus();
        }
        // Check the next unchecked subtask of a task, by task title.
        // Used by job-application automation:
        // qs -c ii ipc call grit completeNextSubtask "Apply for 10 jobs"
        function completeNextSubtask(taskTitle: string): string {
            const wanted = taskTitle.trim().toLowerCase();
            const task = GritStore.db.tasks.find(t => !t.archived && (t.title ?? "").trim().toLowerCase() === wanted);
            if (!task)
                return "task not found: " + taskTitle;
            const subs = task.subtasks ?? [];
            const next = subs.find(s => !GritStore.subtaskDone(task, s));
            if (!next)
                return "all subtasks already done: " + taskTitle;
            const res = GritStore.toggleSubtask(task, next.id);
            return "checked subtask '" + next.title + "'" + (res.parentCompleted ? " (task completed!)" : "");
        }
    }

    GlobalShortcut {
        name: "gritToggle"
        description: "Toggles the Grit life tracker panel"

        onPressed: {
            GlobalStates.gritOpen = !GlobalStates.gritOpen;
        }
    }
}
