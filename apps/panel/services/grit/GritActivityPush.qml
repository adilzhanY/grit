pragma Singleton

import QtQuick
import Quickshell

/**
 * Sends one row per day of the Activity page to the cloud, so the phone can show it.
 *
 * Off until the owner creates the table with supabase/activity.sql: these rows hold the
 * names of apps and websites, so nothing leaves the PC before that. Old days are sent
 * once, today and yesterday again whenever they changed.
 */
Singleton {
    id: root

    // Referenced from Grit.qml to keep this singleton alive from shell start
    readonly property bool armed: true

    property var known: null // {day: true} for the days in the cloud, null until asked
    property var sent: ({})  // day -> what was sent last, for the two days that still change
    property bool busy: false
    property var queue: []

    Timer {
        interval: 600000
        running: GritApi.loggedIn
        repeat: true
        triggeredOnStart: true
        onTriggered: root.start()
    }

    Connections {
        target: GritApi
        function onSignedOut() {
            root.known = null;
            root.sent = ({});
        }
    }

    // A pause between two days keeps the first run (months of days) from loading the PC
    Timer {
        id: next
        interval: 3000
        onTriggered: root.sendNext()
    }

    function start() {
        if (root.busy)
            return;
        root.busy = true;
        if (root.known)
            return root.plan();
        // shortcut: 1000 days in one answer, page through it after May 2029.
        GritApi.rest("GET", `activity?select=id&user_id=eq.${GritApi.userId}&limit=1000`, null, (status, rows) => {
            if (status !== 200 || !rows) { // 404: the owner has not created the table
                root.busy = false;
                return;
            }
            const known = {};
            rows.forEach(r => known[r.id] = true);
            root.known = known;
            root.plan();
        });
    }

    function plan() {
        const today = GritActivity.localToday();
        const fresh = [today, GritActivity.addDays(today, -1)];
        const days = fresh.slice();
        for (let d = GritActivity.addDays(today, -2); d >= GritActivity.dataEpoch; d = GritActivity.addDays(d, -1)) {
            if (!root.known[d])
                days.push(d);
        }
        root.queue = days;
        root.sendNext();
    }

    function sendNext() {
        if (root.queue.length === 0 || !GritApi.loggedIn) {
            root.busy = false;
            return;
        }
        const day = root.queue[0];
        root.read(day, data => {
            if (!data) { // a local server is not running: try again at the next round
                root.busy = false;
                return;
            }
            const text = JSON.stringify(data);
            const done = () => {
                root.queue = root.queue.slice(1);
                next.start();
            };
            if (root.sent[day] === text)
                return done();
            GritApi.upsert("activity", [{ user_id: GritApi.userId, id: day, data: data, deleted: false }], status => {
                if (status < 200 || status >= 300) {
                    root.busy = false;
                    return;
                }
                root.known[day] = true;
                root.sent = Object.assign({}, root.sent, { [day]: text });
                done();
            });
        });
    }

    function request(method, url, headers, body, callback) {
        const xhr = new XMLHttpRequest();
        xhr.open(method, url);
        for (const key in headers)
            xhr.setRequestHeader(key, headers[key]);
        xhr.onreadystatechange = () => {
            if (xhr.readyState !== XMLHttpRequest.DONE)
                return;
            let parsed = null;
            try {
                parsed = xhr.status === 200 ? JSON.parse(xhr.responseText) : null;
            } catch (e) {}
            callback(parsed);
        };
        xhr.send(body);
    }

    /** One day as {date, hours: [{app: seconds} x 24], screens, domains, coding}, or null. */
    function read(day, callback) {
        const act = GritActivity;
        const whole = obj => {
            const out = {};
            for (const k in obj) {
                if (obj[k] >= 1)
                    out[k] = Math.round(obj[k]);
            }
            return out;
        };
        root.request("GET", `${act.awUrl}/buckets/`, {}, undefined, ids => {
            const query = ids ? act.queryFor(Object.keys(ids)) : null;
            if (!query)
                return callback(null);
            const hours = act.hoursOf(day);
            root.request("POST", `${act.awUrl}/query/`, { "Content-Type": "application/json" }, JSON.stringify({
                timeperiods: hours.map(b => `${b.startIso}/${b.endIso}`),
                query: query
            }), periods => {
                if (!periods)
                    return callback(null);
                const sum = act.sumPeriods(hours, periods);
                const finish = coding => callback({
                    date: day,
                    hours: sum.rows.map(r => whole(r.perApp)),
                    screens: whole(sum.screens),
                    domains: whole(sum.domains),
                    coding: {
                        total: Math.round(coding.total), ai: Math.round(coding.ai),
                        projects: whole(coding.projects), languages: whole(coding.languages), models: whole(coding.models)
                    }
                });
                if (act.wakapiKey === "")
                    return finish(act.sumCoding({}));
                root.request("GET", `${act.wakapiUrl}/api/compat/wakatime/v1/users/current/summaries?start=${day}&end=${day}`,
                    { "Authorization": `Basic ${act.b64(act.wakapiKey)}` }, undefined,
                    resp => resp ? finish(act.sumCoding(resp)) : callback(null));
            });
        });
    }
}
