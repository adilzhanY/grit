pragma Singleton

import QtQuick
import Quickshell
import qs
import qs.modules.common
import "GritCore.js" as Core

/**
 * Delta sync between GritStore and Supabase, ported from the web app's
 * sync.ts. First pull rows past the pull cursor (server clock) and merge them
 * with our unsent changes field by field (Core.settleRow), then push the rows
 * dirtied since the push cursor (device clock). Tombstones carry deletes.
 * Pushing first sent whole rows over a change of the phone nobody had seen.
 */
Singleton {
    id: root

    property bool syncing: false
    property real lastSyncAt: 0
    property string errorMessage: ""
    property bool everSynced: false

    // local table -> remote table
    readonly property var remoteNames: ({
        tasks: "tasks", completions: "completions", ledger: "ledger",
        settings: "settings", lists: "lists", foods: "foods",
        dayLogs: "day_logs", focus: "focus", spendings: "spendings",
        subscriptions: "subscriptions", measurements: "measurements", rewards: "rewards"
    })
    readonly property var tableList: ["tasks", "completions", "ledger", "settings", "lists", "foods", "dayLogs", "focus", "spendings", "subscriptions", "measurements", "rewards"]

    /**
     * Tables the server does not have yet. A table added to the app before its
     * SQL is applied used to abort the whole cycle on the first 404, which took
     * every other table's sync down with it. Now the missing one is skipped and
     * named, and only its own push cursor is held back (see below), so nothing
     * written during the gap is lost once the table finally appears.
     */
    property var missingTables: []

    /** The push cursor of one table the server lacks. It got nothing yet, so all its rows count as unsent. */
    function heldKey(name) {
        return `push.${GritApi.userId}.${name}`;
    }

    function noteMissing(name) {
        root.cursorSet(root.heldKey(name), 0);
        if (root.missingTables.indexOf(name) < 0)
            root.missingTables = root.missingTables.concat([name]);
    }

    /** PostgREST answers 404 with PGRST205 for a table it does not know. Any other 404 is a problem on the way. */
    function isMissingTable(status, resp) {
        return status === 404 && resp?.code === "PGRST205";
    }

    /**
     * Every pull looks back this far. The tables are read one after another but
     * share one cursor, so a phone that writes "completions" and "ledger" in the
     * middle of a cycle moved the cursor past a row this device had not seen.
     */
    readonly property int pullOverlap: 5 * 60 * 1000
    /** "table/id" -> server time of the version already taken, so looking back changes nothing twice. */
    property var applied: ({})

    // Largest epoch-ms a Date can represent; guards cursor corruption (see web sync.ts)
    readonly property real maxTs: 8.64e15

    function cursorGet(key) {
        const n = Number(GritStore.cursors[key] ?? 0);
        return (isFinite(n) && n >= 0 && n <= root.maxTs) ? n : 0;
    }

    function cursorSet(key, ms) {
        const c = GritStore.cursors;
        c[key] = ms;
        GritStore.cursors = c;
        // Debounced: this fires two or three times a cycle and each save is a
        // stringify of the whole database. A cursor lost to a crash only costs
        // one redundant push or pull, which both sides already tolerate.
        GritStore.saveSoon();
    }

    function resetCursors() {
        const uid = GritApi.userId;
        root.cursorSet(`push.${uid}`, 0);
        root.cursorSet(`pull.${uid}`, 0);
        root.applied = {};
    }

    // ---------- The sync cycle ----------

    function sync() {
        if (!GritApi.loggedIn || !GritStore.loaded || root.syncing)
            return;
        root.syncing = true;
        root.errorMessage = "";
        root.missingTables = [];

        const userId = GritApi.userId;
        // A held-back table has a cursor of its own, every other one shares push.<user>
        const pushSince = {};
        for (const name of root.tableList)
            pushSince[name] = root.cursorGet(GritStore.cursors[root.heldKey(name)] === undefined ? `push.${userId}` : root.heldKey(name));
        const startedAt = Date.now();

        // Backfill missing updatedAt + clamp future stamps (clock-skew repair),
        // suppressed so values are written verbatim.
        GritStore.suppress = true;
        try {
            for (const name of root.tableList) {
                for (const row of GritStore.db[name]) {
                    if (row.updatedAt === undefined || row.updatedAt > startedAt)
                        row.updatedAt = startedAt;
                }
            }
        } finally {
            GritStore.suppress = false;
        }

        const steps = [];
        const pullSince = root.cursorGet(`pull.${userId}`);
        let maxSeen = pullSince;

        // ---- Pull ----
        for (const name of root.tableList) {
            steps.push(next => {
                GritApi.pullSince(root.remoteNames[name], new Date(Math.max(0, pullSince - root.pullOverlap)).toISOString(), (status, rows) => {
                    if (root.isMissingTable(status, rows)) {
                        root.noteMissing(name);
                        return next(null);
                    }
                    if (status !== 200)
                        return next(`pull ${name}: HTTP ${status}`);
                    if (!rows || rows.length === 0)
                        return next(null);
                    GritStore.suppress = true;
                    GritStore.beginBatch();
                    try {
                        for (const row of rows) {
                            const remoteMs = new Date(row.updated_at).getTime();
                            if (isFinite(remoteMs) && remoteMs > maxSeen && remoteMs <= root.maxTs)
                                maxSeen = remoteMs;
                            if (root.applied[`${name}/${row.id}`] === row.updated_at)
                                continue;
                            root.applied[`${name}/${row.id}`] = row.updated_at;
                            root.receive(name, row, remoteMs, pushSince[name]);
                        }
                    } finally {
                        // endBatch first, so the single coalesced recompute still
                        // runs under suppress, exactly as each per-row one did.
                        GritStore.endBatch();
                        GritStore.suppress = false;
                    }
                    next(null);
                });
            });
        }

        // ---- Push dirty rows, then tombstones, per table ----
        let pushedAt = 0;
        steps.push(next => {
            // The rows of a table are read when its turn comes, never before this moment.
            pushedAt = Date.now();
            next(null);
        });
        for (const name of root.tableList) {
            steps.push(next => {
                const rows = GritStore.db[name].filter(r => (r.updatedAt ?? 0) > pushSince[name]);
                root.push(name, rows.map(r => ({ id: r.id, data: r, updatedAt: r.updatedAt, deleted: false })), pushedAt, next);
            });
            steps.push(next => {
                const tombs = GritStore.db.tombstones.filter(t => t.table === name && t.updatedAt > pushSince[name]);
                root.push(name, tombs.map(t => ({ id: t.id, data: {}, updatedAt: t.updatedAt, deleted: true })), pushedAt, next);
            });
        }

        // ---- Advance the push cursor ----
        steps.push(next => {
            // Only a missing table offers its rows again next cycle. Holding back
            // the shared cursor sent weeks of old rows of EVERY table again each
            // minute, and they overwrote what another device had changed since.
            const cursors = GritStore.cursors;
            for (const name of root.tableList) {
                if (root.missingTables.indexOf(name) < 0)
                    delete cursors[root.heldKey(name)];
            }
            root.cursorSet(`push.${userId}`, pushedAt - 1); // a change in this very millisecond goes out again
            next(null);
        });

        root.runSteps(steps, err => {
            if (err) {
                root.errorMessage = err;
                console.log("[GritSync]", err);
            } else {
                root.cursorSet(`pull.${userId}`, Math.max(pullSince, maxSeen));
                root.lastSyncAt = Date.now();
                root.everSynced = true;
                if (root.missingTables.length > 0) {
                    root.errorMessage = `No cloud table yet: ${root.missingTables.join(", ")}. ` +
                        `Run supabase/schema.sql.`;
                }
            }
            root.syncing = false;
        });
    }

    /** One row of the server, taken as it is or merged with our unsent change. */
    function receive(name, row, remoteMs, pushSince) {
        const key = `${name}/${row.id}`;
        const theirs = row.deleted ? null : Object.assign({}, row.data);
        const mine = GritStore.getRow(name, row.id) ?? null;
        const tomb = mine ? undefined : GritStore.db.tombstones.find(t => t.table === name && t.id === row.id);
        const mineAt = mine?.updatedAt ?? tomb?.updatedAt ?? 0;
        const kept = mineAt > pushSince
            ? Core.settleRow(name, GritStore.bases[key], mine, theirs, mineAt, row.deleted ? remoteMs : theirs.updatedAt ?? remoteMs)
            : theirs;
        if (kept === theirs) {
            delete GritStore.bases[key];
            if (!theirs)
                GritStore.deleteRow(name, row.id);
            else // Not newer than the push cursor, or our next push would send it back
                GritStore.putRow(name, Object.assign(theirs, { updatedAt: pushSince }));
        } else if (kept) {
            GritStore.bases[key] = theirs;
            GritStore.putRow(name, Object.assign({}, kept, { updatedAt: mineAt }));
        }
    }

    function push(name, changes, pushedAt, next) {
        if (changes.length === 0 || root.missingTables.indexOf(name) >= 0)
            return next(null);
        // Whatever changes from now on differs from what is on its way.
        const bases = {};
        for (const c of changes) {
            const key = `${name}/${c.id}`;
            if (key in GritStore.bases)
                bases[key] = GritStore.bases[key];
            delete GritStore.bases[key];
        }
        const payload = changes.map(c => ({
            id: String(c.id),
            user_id: GritApi.userId,
            data: c.data,
            updated_at: new Date(c.updatedAt ?? Date.now()).toISOString(),
            deleted: c.deleted
        }));
        GritApi.upsert(root.remoteNames[name], payload, (status, resp) => {
            if (status >= 200 && status < 300) {
                // The next cycle offers these again, because the cursor stops before them.
                for (const c of changes) {
                    const key = `${name}/${c.id}`;
                    if (!c.deleted && c.updatedAt >= pushedAt && !(key in GritStore.bases))
                        GritStore.bases[key] = JSON.parse(JSON.stringify(c.data));
                }
                return next(null);
            }
            Object.assign(GritStore.bases, bases);
            if (root.isMissingTable(status, resp)) {
                root.noteMissing(name);
                return next(null);
            }
            next(`push ${name}: HTTP ${status}`);
        });
    }

    /** Run async steps sequentially; abort on first error. */
    function runSteps(steps, done) {
        let i = 0;
        function nextStep(err) {
            if (err)
                return done(err);
            if (i >= steps.length)
                return done(null);
            const step = steps[i++];
            step(nextStep);
        }
        nextStep(null);
    }

    // ---------- Triggers ----------

    Connections {
        target: GritApi
        function onSignedIn() {
            root.sync();
        }
    }

    // Debounced push after local mutations (mirrors the web app's 700ms)
    Timer {
        id: changeDebounce
        interval: 700
        repeat: false
        onTriggered: root.sync()
    }

    Connections {
        target: GritStore
        function onLocalChange() {
            if (GritApi.loggedIn)
                changeDebounce.restart();
        }
    }

    // Pull poll: fast while the panel is open, relaxed otherwise
    Timer {
        interval: GlobalStates.gritOpen ? 10000 : 60000
        running: GritApi.loggedIn && GritStore.loaded
        repeat: true
        onTriggered: root.sync()
    }

    Connections {
        target: GlobalStates
        function onGritOpenChanged() {
            if (GlobalStates.gritOpen)
                root.sync();
        }
    }
}
