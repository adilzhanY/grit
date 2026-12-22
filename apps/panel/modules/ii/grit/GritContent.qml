pragma ComponentBehavior: Bound
import qs
import qs.services
import qs.services.grit
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.iris
import qs.modules.mac
import QtQuick
import QtQuick.Effects
import QtQuick.Layouts
import "../../../services/grit/GritCore.js" as Core

/**
 * The Grit window: views in the glass sidebar with the level and the account
 * under them, the view's title and tools in the toolbar, the view below. The
 * current view lives in GlobalStates.gritView so it's scriptable via IPC.
 */
Item {
    id: root

    readonly property string currentView: GlobalStates.gritView

    // Pin keeps the space free (Grit.qml owns the state)
    property bool pinned: false
    signal pinToggled
    signal closeRequested
    property var backdrop
    property bool signedIn: GritApi.loggedIn

    /** The canonical rail, in the order it was written. Sorted for display below. */
    readonly property var navEntries: {
        const entries = [
            { id: "myday", name: Translation.tr("My Day"), symbol: "sun.max.fill", tint: Mac.orange },
            { id: "important", name: Translation.tr("Important"), symbol: "star.fill", tint: Mac.yellow },
            { id: "planned", name: Translation.tr("Planned"), symbol: "calendar", tint: Mac.red },
            { id: "must", name: Translation.tr("Must"), symbol: "flame.fill", tint: Mac.red },
            { id: "calories", name: Translation.tr("Calories"), symbol: "figure.walk", tint: Mac.cyan },
            { id: "body", name: Translation.tr("Body"), symbol: "ruler.fill", tint: Mac.teal },
            { id: "food", name: Translation.tr("Daily Log"), symbol: "leaf.fill", tint: Mac.green },
            { id: "bad", name: Translation.tr("Bad"), symbol: "hand.thumbsdown.fill", tint: Mac.gray },
            { id: "cool", name: Translation.tr("Cool"), symbol: "sparkles", tint: Mac.purple },
            { id: "impossible", name: Translation.tr("Impossible"), symbol: "crown.fill", tint: Mac.indigo },
            { id: "focus", name: Translation.tr("Focus"), symbol: "timer", tint: Mac.blue },
            { id: "activity", name: Translation.tr("Activity"), symbol: "waveform.path.ecg", tint: Mac.pink }
        ];
        for (const list of GritStore.customLists)
            entries.push({ id: `list:${list.id}`, name: list.name, symbol: "list.bullet", tint: Mac.blue });
        return entries;
    }

    /**
     * The head of the rail is fixed by hand and never moves, however the usage
     * numbers fall. These are the views worth reaching for by muscle memory, so
     * a busy week must not be able to push one of them down a row.
     */
    readonly property var pinnedOrder: ["myday", "focus", "activity", "food", "calories", "bad"]

    /**
     * Everything below the fixed head is ranked by how often it gets edited.
     * Scores are snapshotted when the panel opens rather than read live, so the
     * rail holds still while it is on screen: a list that climbed a rank the
     * moment you ticked something would move the row out from under the pointer
     * and the next click would land on the wrong view.
     *
     * Ties fall back to the canonical order, so with no history at all the tail
     * reads exactly like the old static list.
     */
    property var navScores: ({})

    function refreshNavOrder() {
        root.navScores = GritNavUsage.snapshot();
    }

    readonly property var orderedNavEntries: {
        const entries = root.navEntries;
        const scores = root.navScores;
        const pinned = root.pinnedOrder;

        const head = [];
        for (const id of pinned) {
            const entry = entries.find(e => e.id === id);
            if (entry)
                head.push(entry);
        }
        const tail = entries
            .filter(e => pinned.indexOf(e.id) < 0)
            .map((e, i) => ({ entry: e, i: i, score: scores[e.id] ?? 0 }))
            .sort((a, b) => (b.score - a.score) || (a.i - b.i))
            .map(x => x.entry);
        return head.concat(tail);
    }

    Connections {
        target: GlobalStates
        function onGritOpenChanged() {
            if (GlobalStates.gritOpen)
                root.refreshNavOrder();
        }
    }

    // The usage file is read asynchronously. If the panel wins that race on the
    // first open after a shell start, sort again the moment it lands: fires once,
    // before the user has had time to aim at anything.
    Connections {
        target: GritNavUsage
        function onLoadedChanged() {
            if (GritNavUsage.loaded)
                root.refreshNavOrder();
        }
    }

    Component.onCompleted: root.refreshNavOrder()

    // ---------------- Vim keyboard layer ----------------

    /**
     * Mnemonic letters for the whole rail (tab-hint mode, g): word initials
     * first, then any letter of the name, then a home-row fallback. Assigned
     * in display order, so the pinned head gets first pick and its letters
     * stay stable no matter how the ranked tail moves.
     */
    readonly property var tabHintMap: {
        const entries = root.orderedNavEntries.concat(root.pinnedEntries);
        const used = new Set();
        const map = {};
        for (const e of entries) {
            const name = e.name.toLowerCase();
            const candidates = name.split(/\s+/).map(w => w[0]).concat(Array.from(name));
            let letter = "";
            for (const c of candidates) {
                if (/^[a-z0-9]$/.test(c) && !used.has(c)) {
                    letter = c;
                    break;
                }
            }
            if (letter === "") {
                for (const c of "asdfghjklqwertyuiopzxcvbnm") {
                    if (!used.has(c)) {
                        letter = c;
                        break;
                    }
                }
            }
            if (letter !== "") {
                used.add(letter);
                map[e.id] = letter;
            }
        }
        return map;
    }

    readonly property string keyModeName: GritKeys.insertActive ? "INSERT"
        : GritKeys.cheatsheetOpen ? "KEYS"
        : GritKeys.mode === "hint" ? "JUMP"
        : GritKeys.mode === "tabhint" ? "TABS"
        : GritKeys.mode === "leader" ? "LEADER" : "NORMAL"

    Connections {
        target: GritKeys
        function onTabLetter(letter) {
            const map = root.tabHintMap;
            for (const id in map) {
                if (map[id] === letter) {
                    GlobalStates.gritView = id;
                    GritKeys.mode = "normal";
                    return;
                }
            }
            // no match: stay in tab-hint mode so a typo costs nothing
        }
        function onTabIndex(index) {
            const id = root.pinnedOrder[index];
            if (id !== undefined)
                GlobalStates.gritView = id;
        }
        function onLeaderCommand(cmd) {
            switch (cmd) {
            case "shop":
                GlobalStates.gritView = "shop";
                break;
            case "stats":
                GlobalStates.gritView = "stats";
                break;
            case "spendings":
                GlobalStates.gritView = "spendings";
                break;
            case "subscriptions":
                GlobalStates.gritView = "subscriptions";
                break;
            case "body":
                GlobalStates.gritView = "body";
                break;
            case "restday":
                if (GritStore.restDayUsedToday)
                    GritToast.show(Translation.tr("Already resting today"), "hotel");
                else if (GritStore.spendRestDay())
                    GritToast.show(Translation.tr("Rest day spent. Streak held."), "hotel");
                else
                    GritToast.show(Translation.tr("No rest days banked"), "hotel");
                break;
            }
        }
    }

    // Dialogs and the login gate own the keyboard while they are up
    Binding {
        target: GritKeys
        property: "suspended"
        value: root.showAddSheet || root.showNewListDialog || root.showRenameListDialog
            || GritConfirm.show || GritEdit.show || !root.signedIn
    }

    // Pinned to the bottom of the rail, just above the account row.
    readonly property var pinnedEntries: [
        { id: "spendings", name: Translation.tr("Spendings"), symbol: "creditcard.fill", tint: Mac.green },
        { id: "subscriptions", name: Translation.tr("Subscriptions"), symbol: "arrow.triangle.2.circlepath", tint: Mac.blue },
        { id: "shop", name: Translation.tr("Shop"), symbol: "gift.fill", tint: Mac.pink },
        { id: "stats", name: Translation.tr("Stats"), symbol: "chart.bar.fill", tint: Mac.orange }
    ]

    readonly property string viewTitle: {
        const pinned = root.pinnedEntries.find(e => e.id === root.currentView);
        if (pinned)
            return pinned.name;
        const entry = root.navEntries.find(e => e.id === root.currentView);
        return entry ? entry.name : "Grit";
    }

    property bool showAddSheet: false
    property bool showNewListDialog: false
    property bool showRenameListDialog: false

    // The vim layer's mark on a sidebar row: its letter in tab-hint mode
    component NavRow: MacSidebarRow {
        id: nav
        required property var modelData
        width: parent?.width ?? 0
        symbol: modelData.symbol
        tint: modelData.tint
        label: modelData.name
        selected: root.currentView === modelData.id
        onClicked: GlobalStates.gritView = modelData.id

        IrisKeycap {
            readonly property string letter: root.tabHintMap[nav.modelData.id] ?? ""
            visible: GritKeys.mode === "tabhint" && letter !== ""
            anchors { right: parent.right; rightMargin: Mac.pt(6); verticalCenter: parent.verticalCenter }
            variant: "on"
            mono: true
            text: letter
        }
    }

    function askDeleteList() {
        const listId = root.currentView.slice(5);
        const listName = root.viewTitle;
        GritConfirm.ask(
            Translation.tr("Delete list?"),
            Translation.tr("\"%1\" and all of its tasks will be deleted").arg(listName),
            () => {
                GlobalStates.gritView = "myday";
                GritStore.deleteCustomList(listId);
                // Otherwise the dead list's rank lingers
                // and a later list reusing the id inherits it.
                GritNavUsage.forget(`list:${listId}`);
            });
    }

    Component {
        id: sidebarPart
        Item {
            MacScroll {
                id: navScroll
                anchors { left: parent.left; right: parent.right; top: parent.top; bottom: foot.top }
                contentHeight: navColumn.height

                Column {
                    id: navColumn
                    x: Mac.pt(8)
                    width: navScroll.width - 2 * x
                    bottomPadding: Mac.pt(8)

                    Repeater {
                        model: root.orderedNavEntries
                        delegate: NavRow {}
                    }
                    MacSidebarRow {
                        width: parent.width
                        symbol: "plus"
                        tint: Mac.label2
                        label: Translation.tr("New list")
                        onClicked: root.showNewListDialog = true
                    }
                }
            }

            Column {
                id: foot
                anchors { left: parent.left; right: parent.right; bottom: parent.bottom; margins: Mac.pt(8) }

                Rectangle { width: parent.width; height: 1; color: Mac.separator }
                Item { width: 1; height: Mac.pt(6) }
                Repeater {
                    model: root.pinnedEntries
                    delegate: NavRow {}
                }
                Item { width: 1; height: Mac.pt(10) }

                // The level: number, today's XP, the way to the next one
                Column {
                    x: Mac.pt(8)
                    width: parent.width - 2 * x
                    spacing: Mac.pt(5)

                    Item {
                        width: parent.width
                        height: levelText.implicitHeight
                        T {
                            id: levelText
                            text: Translation.tr("Level %1").arg(GritStore.levelInfo.level)
                            font.weight: Font.DemiBold
                        }
                        T {
                            anchors { right: parent.right; baseline: levelText.baseline }
                            text: `${Core.fmtXp(GritStore.xpToday)} ${Translation.tr("today")}`
                            size: Mac.type.caption
                            font.features: { "tnum": 1 }
                            color: GritStore.xpToday >= 0 ? Mac.label2 : Mac.red
                        }
                    }
                    MacProgress {
                        width: parent.width
                        value: GritStore.levelInfo.progress
                    }
                    T {
                        text: `${GritStore.levelInfo.xpIntoLevel} / ${GritStore.levelInfo.xpForThisLevel} XP`
                        size: Mac.type.caption
                        font.features: { "tnum": 1 }
                        color: Mac.label2
                    }
                }
                Item { width: 1; height: Mac.pt(6) }

                // Sync + account
                Item {
                    x: Mac.pt(8)
                    width: parent.width - x
                    height: Mac.sidebarRow

                    MouseArea {
                        id: syncDot
                        anchors.verticalCenter: parent.verticalCenter
                        width: Mac.pt(8)
                        height: width
                        hoverEnabled: true
                        Rectangle {
                            anchors.fill: parent
                            radius: width / 2
                            color: GritSync.errorMessage !== "" ? Mac.red : GritSync.syncing ? Mac.orange : Mac.green
                        }
                        IrisToolTip {
                            text: GritSync.errorMessage !== "" ? GritSync.errorMessage
                                : GritSync.syncing ? Translation.tr("Syncing…") : GritApi.userEmail
                        }
                    }
                    T {
                        anchors { left: syncDot.right; leftMargin: Mac.pt(8); right: signOut.left; verticalCenter: parent.verticalCenter }
                        text: GritSync.syncing ? Translation.tr("Syncing…") : GritApi.userEmail.split("@")[0]
                        size: Mac.type.caption
                        color: Mac.label2
                        elide: Text.ElideRight
                    }
                    IrisDisc {
                        id: signOut
                        anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                        size: Mac.pt(26)
                        tone: "ghost"
                        icon: "logout"
                        clickable: true
                        tip: Translation.tr("Sign out")
                        onClicked: GritApi.signOut()
                    }
                }
            }
        }
    }

    Component {
        id: toolbarPart
        Item {
            readonly property bool isList: root.currentView.startsWith("list:")
            T {
                anchors { left: parent.left; leftMargin: Mac.pt(4); right: tools.left; rightMargin: Mac.pt(8); verticalCenter: parent.verticalCenter }
                text: root.viewTitle
                size: Mac.type.title2
                font.weight: Font.Bold
                elide: Text.ElideRight
            }
            Row {
                id: tools
                anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                spacing: Mac.pt(8)
                MacToolGroup {
                    visible: isList
                    backdrop: win.contentGlass
                    items: [{ symbol: "pencil", tip: Translation.tr("Rename list") }, { symbol: "trash", tip: Translation.tr("Delete list") }]
                    onClicked: i => i === 0 ? root.showRenameListDialog = true : root.askDeleteList()
                }
                MacToolGroup {
                    backdrop: win.contentGlass
                    items: [{ symbol: root.pinned ? "pin.fill" : "pin", on: root.pinned,
                        tip: root.pinned ? Translation.tr("Unpin (Ctrl+P)") : Translation.tr("Pin, keep the space free (Ctrl+P)") }]
                    onClicked: root.pinToggled()
                }
            }
        }
    }

    MacWindow {
        id: win
        anchors.fill: parent
        backdrop: root.backdrop
        active: true
        canMinimize: false
        canZoom: false
        resizable: false
        title: root.signedIn ? "" : "Grit"
        hasSidebar: root.signedIn
        sidebarWidth: Math.round(Mac.pt(196) / 4) * 4 - Mac.sidebarInset
        sidebar: sidebarPart
        toolbar: root.signedIn ? toolbarPart : null
        onClosed: root.closeRequested()

        Loader {
            anchors.fill: parent
            active: GritApi.sessionLoaded && !root.signedIn
            sourceComponent: LoginView {}
        }

        // ---- Content column ----
        ColumnLayout {
            anchors { fill: parent; leftMargin: Mac.pt(16); rightMargin: Mac.pt(16); bottomMargin: Mac.pt(12) }
            visible: root.signedIn
            spacing: UiScale.px(10)

            // View content: the loader fades and shifts on view switches
            Item {
                Layout.fillWidth: true
                Layout.fillHeight: true
                Loader {
                    id: viewLoader
                    anchors.fill: parent
                    // Slides in from the right on every view change, like the
                    // right panel's lists
                    transform: Translate { id: viewShift }
                    onLoaded: {
                        if (item.dialogHost !== undefined)
                            item.dialogHost = overlay;
                    }
                    sourceComponent: {
                        if (root.currentView === "food")
                            return foodViewComponent;
                        if (root.currentView === "calories")
                            return caloriesViewComponent;
                        if (root.currentView === "body")
                            return bodyViewComponent;
                        if (root.currentView === "focus")
                            return focusViewComponent;
                        if (root.currentView === "activity")
                            return activityViewComponent;
                        if (root.currentView === "stats")
                            return statsViewComponent;
                        if (root.currentView === "shop")
                            return shopViewComponent;
                        if (root.currentView === "spendings")
                            return spendingsViewComponent;
                        if (root.currentView === "subscriptions")
                            return subscriptionsViewComponent;
                        return tasksViewComponent;
                    }

                    Behavior on opacity {
                        animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
                    }
                }
            }

            Component {
                id: tasksViewComponent
                TasksView {
                    viewId: root.currentView
                    onRequestAdvanced: root.showAddSheet = true
                }
            }
            Component {
                id: foodViewComponent
                FoodLogView {}
            }
            Component {
                id: caloriesViewComponent
                CaloriesView {}
            }
            Component {
                id: bodyViewComponent
                BodyView {}
            }
            Component {
                id: focusViewComponent
                FocusView {}
            }
            Component {
                id: activityViewComponent
                ActivityView {}
            }
            Component {
                id: statsViewComponent
                StatsView {}
            }
            Component {
                id: shopViewComponent
                ShopView {}
            }
            Component {
                id: spendingsViewComponent
                SpendingsView {}
            }
            Component {
                id: subscriptionsViewComponent
                SubscriptionsView {}
            }

            // ---- Vim statusline: mode, context, which-key, pending input ----
            Rectangle {
                Layout.fillWidth: true
                visible: GritKeys.active
                implicitHeight: UiScale.px(32)
                radius: UiScale.px(10)
                color: GritColors.raised

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: UiScale.px(4)
                    anchors.rightMargin: UiScale.px(14)
                    spacing: UiScale.px(10)

                    // White when a mode other than NORMAL owns the keys
                    IrisKeycap {
                        text: root.keyModeName
                        mono: true
                        lit: root.keyModeName !== "NORMAL"
                        Behavior on implicitWidth {
                            SpringAnimation { spring: Iris.sizeSpring; damping: 0.38; epsilon: 0.3 }
                        }
                    }

                    IrisText {
                        text: GritKeys.focusedIndex >= 0
                            ? `${root.viewTitle} · ${GritKeys.focusedIndex + 1}/${GritKeys.cardIds.length}`
                            : root.viewTitle
                        role: "caption"
                    }

                    Item { Layout.fillWidth: true }

                    // Which-key bar, leader mode only
                    RowLayout {
                        visible: GritKeys.mode === "leader"
                        spacing: UiScale.px(10)

                        Repeater {
                            model: [
                                { k: "t", label: Translation.tr("tabs") },
                                { k: "r", label: Translation.tr("rest day") },
                                { k: "s", label: Translation.tr("shop") },
                                { k: "i", label: Translation.tr("stats") },
                                { k: "m", label: Translation.tr("money") },
                                { k: "u", label: Translation.tr("subs") },
                                { k: "b", label: Translation.tr("body") },
                                { k: "?", label: Translation.tr("keys") }
                            ]
                            delegate: RowLayout {
                                required property var modelData
                                spacing: UiScale.px(3)

                                IrisText {
                                    text: parent.modelData.k
                                    role: "caption"
                                    font.family: Mac.mono
                                    font.weight: Font.Bold
                                    color: Iris.fg
                                }
                                IrisText {
                                    text: parent.modelData.label
                                    role: "caption"
                                }
                            }
                        }
                    }

                    IrisText {
                        visible: text !== ""
                        text: GritKeys.pending !== "" ? GritKeys.pending + "·"
                            : GritKeys.mode === "hint" ? Translation.tr("pick a card")
                            : GritKeys.mode === "tabhint" ? Translation.tr("pick a tab") : ""
                        role: "caption"
                        font.family: Mac.mono
                        font.weight: Font.Bold
                        color: Iris.fg
                    }
                }
            }

        }
    }

    // Fade and slide view switches
    onCurrentViewChanged: {
        viewSwitchAnim.restart();
    }
    SequentialAnimation {
        id: viewSwitchAnim
        PropertyAction { target: viewLoader; property: "opacity"; value: 0 }
        PropertyAction { target: viewShift; property: "x"; value: UiScale.px(28) }
        PauseAnimation { duration: 20 }
        PropertyAction { target: viewLoader; property: "opacity"; value: 1 }
        NumberAnimation { target: viewShift; property: "x"; to: 0; duration: 320; easing.type: Easing.OutCubic }
    }

    onShowAddSheetChanged: if (showAddSheet) addSheet.open()
    onShowNewListDialogChanged: if (showNewListDialog) newListDialog.open()
    onShowRenameListDialogChanged: if (showRenameListDialog) renameListDialog.open()

    // The panel stays at its edge
    // library: MacWindow has no switch for its drag handler, this strip takes the press first
    MouseArea {
        x: win.lightsWidth + Mac.pt(8)
        width: parent.width - x - Mac.pt(root.currentView.startsWith("list:") ? 150 : 60)
        height: win.toolbarHeight
        preventStealing: true
    }

    // Sheets and the toast cover the whole window, cut to its corners
    Item {
        id: overlay
        anchors.fill: parent
        layer.enabled: children.some(c => c.visible)
        layer.effect: MultiEffect { maskEnabled: true; maskSource: corners; maskThresholdMin: 0.5; maskSpreadAtMin: 1 }

        // ---------------- Transient toast (GritToast.show) ----------------

        // The Iris toast: a dark raised pill rising in at the bottom. GritToast's
        // timer takes it down, so repeated calls extend the same pill.
        IrisToast {
            text: GritToast.shown ? GritToast.message : ""
            icon: GritToast.iconName
        }

        // ---------------- Dialogs ----------------
        // Each opens from its flag and hands the flag back when it closes. The
        // forms are made fresh for every opening (sourceComponent).

        AddTaskSheet {
            id: addSheet
            currentView: root.currentView
            onClosed: root.showAddSheet = false
        }

        IrisDialog {
            id: newListDialog
            backgroundWidth: UiScale.px(340)
            onClosed: root.showNewListDialog = false
            sourceComponent: ColumnLayout {
                id: newListForm
                spacing: UiScale.px(16)

                function confirm() {
                    if (newListNameField.text.trim().length > 0) {
                        const list = GritStore.addCustomList(newListNameField.text);
                        GlobalStates.gritView = `list:${list.id}`;
                    }
                    newListDialog.close();
                }

                IrisText {
                    role: "title"
                    text: Translation.tr("New list")
                }
                IrisField {
                    id: newListNameField
                    Layout.fillWidth: true
                    placeholderText: Translation.tr("List name")
                    onAccepted: newListForm.confirm()
                    Component.onCompleted: forceActiveFocus()
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: UiScale.px(8)
                    Item { Layout.fillWidth: true }
                    IrisPill {
                        text: Translation.tr("Cancel")
                        onClicked: newListDialog.close()
                    }
                    IrisPill {
                        primary: true
                        text: Translation.tr("Create")
                        onClicked: newListForm.confirm()
                    }
                }
            }
        }

        IrisDialog {
            id: renameListDialog
            backgroundWidth: UiScale.px(340)
            onClosed: root.showRenameListDialog = false
            sourceComponent: ColumnLayout {
                id: renameListForm
                spacing: UiScale.px(16)

                function confirm() {
                    if (root.currentView.startsWith("list:"))
                        GritStore.renameCustomList(root.currentView.slice(5), renameListNameField.text);
                    renameListDialog.close();
                }

                IrisText {
                    role: "title"
                    text: Translation.tr("Rename list")
                }
                IrisField {
                    id: renameListNameField
                    Layout.fillWidth: true
                    placeholderText: Translation.tr("List name")
                    text: root.viewTitle
                    onAccepted: renameListForm.confirm()
                    Component.onCompleted: {
                        forceActiveFocus();
                        selectAll();
                    }
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: UiScale.px(8)
                    Item { Layout.fillWidth: true }
                    IrisPill {
                        text: Translation.tr("Cancel")
                        onClicked: renameListDialog.close()
                    }
                    IrisPill {
                        primary: true
                        text: Translation.tr("Rename")
                        onClicked: renameListForm.confirm()
                    }
                }
            }
        }

        // Shared edit-task dialog (GritEdit.open)
        Connections {
            target: GritEdit
            function onShowChanged() {
                if (GritEdit.show)
                    editDialog.open();
            }
        }

        IrisDialog {
            id: editDialog

            readonly property bool isBad: GritEdit.task?.listType === "bad"
            readonly property bool isSub: !!GritEdit.subtask
            // Same rule as the add sheet: one-off lists have nothing to repeat
            readonly property bool showRepeat: !editDialog.isSub && !editDialog.isBad
                && GritEdit.task?.listType !== "cool" && GritEdit.task?.listType !== "impossible"

            backgroundWidth: editDialog.showRepeat ? UiScale.px(410) : UiScale.px(360)
            onClosed: GritEdit.close()
            sourceComponent: ColumnLayout {
                id: editForm
                spacing: UiScale.px(16)

                function save() {
                    const task = GritEdit.task;
                    if (!task)
                        return editDialog.close();
                    const name = editNameField.text.trim();
                    if (editDialog.isSub) {
                        const patch = {};
                        if (name.length > 0)
                            patch.title = name;
                        const raw = editXpField.text.trim();
                        if (raw.length === 0) {
                            patch.xp = null;
                        } else {
                            const v = parseInt(raw);
                            if (!isNaN(v) && v >= 0)
                                patch.xp = v;
                        }
                        GritStore.editSubtask(task, GritEdit.subtask.id, patch);
                        editDialog.close();
                        return;
                    }
                    const patch = {};
                    if (name.length > 0)
                        patch.title = name;
                    const value = parseInt(editXpField.text);
                    if (!isNaN(value) && value >= 0) {
                        if (editDialog.isBad)
                            patch.slipPenalty = value;
                        else
                            patch.points = value;
                    }
                    if (editDialog.showRepeat) {
                        // undefined is how patchRow drops a key, which is exactly
                        // what "Never" means for a task that used to repeat
                        patch.recurrence = editRepeat.buildRecurrence();
                    }
                    GritStore.updateTask(task.id, patch);
                    editDialog.close();
                }

                IrisText {
                    role: "title"
                    text: editDialog.isSub ? Translation.tr("Edit step") : Translation.tr("Edit task")
                }
                IrisField {
                    id: editNameField
                    Layout.fillWidth: true
                    placeholderText: Translation.tr("Name")
                    text: (editDialog.isSub ? GritEdit.subtask?.title : GritEdit.task?.title) ?? ""
                    Component.onCompleted: forceActiveFocus()
                    onAccepted: editForm.save()
                }
                // The field comes filled in, so its name sits above it
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: UiScale.px(4)
                    IrisText {
                        Layout.leftMargin: UiScale.px(6)
                        role: "caption"
                        text: editXpField.placeholderText
                    }
                    IrisField {
                        id: editXpField
                        Layout.preferredWidth: UiScale.px(180)
                        placeholderText: editDialog.isSub ? Translation.tr("XP (empty = auto)")
                            : editDialog.isBad ? Translation.tr("Slip penalty") : Translation.tr("XP reward")
                        text: editDialog.isSub
                            ? (GritEdit.subtask?.xp != null ? `${GritEdit.subtask.xp}` : "")
                            : `${(editDialog.isBad ? GritEdit.task?.slipPenalty : GritEdit.task?.points) ?? 0}`
                        validator: IntValidator { bottom: 0; top: 100000 }
                        onAccepted: editForm.save()
                    }
                }
                GritRecurrenceEditor {
                    id: editRepeat
                    Layout.fillWidth: true
                    visible: editDialog.showRepeat
                    allowNone: GritEdit.task?.listType !== "must"
                    Component.onCompleted: loadFrom(GritEdit.task)
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: UiScale.px(8)
                    Item { Layout.fillWidth: true }
                    IrisPill {
                        text: Translation.tr("Cancel")
                        onClicked: editDialog.close()
                    }
                    IrisPill {
                        primary: true
                        text: Translation.tr("Save")
                        onClicked: editForm.save()
                    }
                }
            }
        }

        // Shared confirmation sheet (GritConfirm.ask): red for destructive
        // actions, white for purchases
        Connections {
            target: GritConfirm
            function onShowChanged() {
                if (GritConfirm.show)
                    confirmSheet.open();
            }
        }

        IrisConfirmSheet {
            id: confirmSheet
            icon: GritConfirm.danger ? "delete" : "paid"
            title: GritConfirm.title
            text: GritConfirm.message
            actionText: GritConfirm.confirmLabel.length > 0
                ? GritConfirm.confirmLabel : Translation.tr("Delete")
            danger: GritConfirm.danger
            onAccepted: GritConfirm.accept()
            onRejected: GritConfirm.dismiss()
        }

        // ---------------- Cheatsheet overlay (?) ----------------

        Loader {
            anchors.fill: parent
            z: 60
            active: GritKeys.cheatsheetOpen
            sourceComponent: Rectangle {
                color: Iris.scrim

                // Any click puts it away, same as any key
                MouseArea {
                    anchors.fill: parent
                    onClicked: GritKeys.cheatsheetOpen = false
                }

                Rectangle {
                    anchors.centerIn: parent
                    width: Math.min(parent.width - UiScale.px(48), sheetColumn.implicitWidth + UiScale.px(56))
                    implicitHeight: sheetColumn.implicitHeight + UiScale.px(48)
                    radius: Mac.pt(26)
                    color: Mac.sheet
                    border.width: 1
                    border.color: Iris.border

                    ColumnLayout {
                        id: sheetColumn
                        anchors.centerIn: parent
                        spacing: UiScale.px(14)

                        IrisText {
                            Layout.alignment: Qt.AlignHCenter
                            role: "title"
                            text: Translation.tr("Keyboard")
                        }

                        GridLayout {
                            columns: 2
                            columnSpacing: UiScale.px(28)
                            rowSpacing: UiScale.px(8)

                            Repeater {
                                model: [
                                    { k: "1..5", d: Translation.tr("Pinned tabs") },
                                    { k: "g", d: Translation.tr("Any tab, by letter") },
                                    { k: "f", d: Translation.tr("Jump to a card") },
                                    { k: "j / k", d: Translation.tr("Next / previous card") },
                                    { k: "x", d: Translation.tr("Toggle done") },
                                    { k: "e", d: Translation.tr("Edit") },
                                    { k: "w", d: Translation.tr("My Day star") },
                                    { k: "o", d: Translation.tr("Subtasks") },
                                    { k: "y", d: Translation.tr("Copy title") },
                                    { k: "dd", d: Translation.tr("Delete") },
                                    { k: "s", d: Translation.tr("Slip (Bad tab)") },
                                    { k: "a", d: Translation.tr("Add task") },
                                    { k: "Space", d: Translation.tr("Leader: t r s i m u ?") },
                                    { k: "Esc", d: Translation.tr("Back, then close") }
                                ]
                                delegate: RowLayout {
                                    required property var modelData
                                    spacing: UiScale.px(10)

                                    IrisKeycap {
                                        Layout.minimumWidth: UiScale.px(34)
                                        text: parent.modelData.k
                                        mono: true
                                    }
                                    IrisText {
                                        role: "label"
                                        text: parent.modelData.d
                                        color: Iris.fg2
                                    }
                                }
                            }
                        }

                        IrisText {
                            Layout.alignment: Qt.AlignHCenter
                            role: "caption"
                            text: Translation.tr("Card keys act on the focused card. Any key closes this.")
                        }
                    }
                }
            }
        }
    }
    Rectangle {
        id: corners
        anchors.fill: parent
        radius: Mac.windowRadius
        visible: false
        layer.enabled: true
    }
}
