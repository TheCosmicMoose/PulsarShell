pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Networking

// Calendar data for the calendar flyout, from pulsar-caldav
// (services/cmd/caldav). The helper keeps everything in
// $XDG_STATE_HOME/PulsarShell/calendar/cache.json, so this works offline;
// changes made offline are queued by the helper and sent on the next sync.
//
// Syncs shortly after startup, every 15 minutes, and when the network comes
// back (so queued changes go out as soon as possible).
Singleton {
    id: root

    readonly property string stateDir: {
        const xdg = Quickshell.env("XDG_STATE_HOME")
        return (xdg ? xdg : Quickshell.env("HOME") + "/.local/state") + "/PulsarShell/calendar"
    }
    readonly property string bin: Quickshell.env("HOME") + "/.local/bin/pulsar-caldav"

    // ---- Cached state (from cache.json) ----
    readonly property var data: {
        const t = cacheFile.text()
        if (!t) return ({})
        try { return JSON.parse(t) } catch (e) { return ({}) }
    }
    readonly property bool signedIn: data.signedIn ?? false
    readonly property string username: data.username ?? ""
    readonly property string serverUrl: data.url ?? ""
    readonly property var calendars: data.calendars ?? []
    readonly property var events: data.events ?? []
    readonly property var todos: data.todos ?? []
    readonly property var defaults: data.defaults ?? ({ events: "", todos: "" })
    readonly property string lastSync: data.lastSync ?? ""
    readonly property string lastError: data.lastError ?? ""
    readonly property int pending: data.pending ?? 0
    readonly property bool offline: lastError.startsWith("offline")

    // ---- Running the helper ----
    property bool busy: false
    property string actionError: ""     // stderr of the last command that failed
    property var queue: []

    signal finished(string command, bool ok)

    function run(args, input) {
        queue = queue.concat([{ args: args, input: input ?? "" }])
        next()
    }

    function next() {
        if (proc.running || queue.length === 0) return
        const job = queue[0]
        queue = queue.slice(1)
        proc.job = job
        proc.command = [bin].concat(job.args)
        busy = true
        proc.running = true
    }

    Process {
        id: proc
        property var job: null
        stdinEnabled: true
        stderr: StdioCollector { id: errOut }
        onStarted: if (job.input !== "") write(job.input + "\n")
        onExited: code => {
            const ok = code === 0
            if (!ok) {
                const lines = errOut.text.trim().split("\n")
                root.actionError = (lines[lines.length - 1] || ("pulsar-caldav exited with " + code)).replace(/^error:\s*/, "")
            } else {
                root.actionError = ""
            }
            root.busy = false
            root.finished(job.args[0], ok)
            cacheFile.reload()
            root.next()
        }
    }

    // ---- Actions ----
    function sync() { if (signedIn) run(["sync"]) }
    function login(url, user, password) { run(["login", "--url", url, "--user", user], password) }
    function logout() { run(["logout"]) }
    function setDefaults(eventsHref, todosHref) {
        run(["set-defaults", "--events", eventsHref ?? "", "--todos", todosHref ?? ""])
    }
    // e: { summary, date ("YYYY-MM-DD"), start/end ("HH:MM" or "" for all-day), location, calendar }
    function addEvent(e) {
        let args = ["add-event", "--summary", e.summary, "--date", e.date]
        if (e.start) args = args.concat(["--start", e.start, "--end", e.end || ""])
        if (e.location) args = args.concat(["--location", e.location])
        if (e.calendar) args = args.concat(["--calendar", e.calendar])
        run(args)
    }
    // t: { summary, due ("YYYY-MM-DD" or ""), calendar }
    function addTodo(t) {
        let args = ["add-todo", "--summary", t.summary]
        if (t.due) args = args.concat(["--due", t.due])
        if (t.calendar) args = args.concat(["--calendar", t.calendar])
        run(args)
    }
    function setTodo(href, done) { run(["set-todo", "--href", href, "--done=" + (done ? "true" : "false")]) }

    // ---- Helpers for the flyout ----
    function calendarOf(href) { return calendars.find(c => c.href === href) ?? null }
    function colorOf(href, fallback) {
        const c = calendarOf(href)
        return c && c.color ? c.color : fallback
    }

    // "YYYY-MM-DD" for a local Date.
    function dayKey(d) {
        return d.getFullYear() + "-" + String(d.getMonth() + 1).padStart(2, "0") + "-" + String(d.getDate()).padStart(2, "0")
    }
    // Start/end of an event as local Dates (all-day dates at local midnight).
    function parseWhen(s, allDay) {
        if (allDay) {
            const p = s.split("-").map(Number)
            return new Date(p[0], p[1] - 1, p[2])
        }
        return new Date(s)
    }
    function startOf(e) { return parseWhen(e.start, e.allDay) }
    function endOf(e) { return parseWhen(e.end, e.allDay) }

    // Events by day ("YYYY-MM-DD" -> [events]); multi-day events on each day.
    readonly property var eventsByDay: {
        const map = {}
        for (const e of events) {
            const s = startOf(e), end = endOf(e)
            const d = new Date(s.getFullYear(), s.getMonth(), s.getDate())
            for (let i = 0; i < 62; i++) {
                const key = dayKey(d)
                ;(map[key] = map[key] || []).push(e)
                d.setDate(d.getDate() + 1)
                if (d >= end) break
            }
        }
        return map
    }
    function eventsOn(date) { return eventsByDay[dayKey(date)] ?? [] }

    // "Synced 5 min ago", "Offline · 2 changes waiting", ...
    function statusText(now) {
        if (!signedIn) return "Not connected"
        if (busy) return "Syncing..."
        if (offline) return "Offline" + (pending > 0 ? "  ·  " + pending + " waiting" : "")
        if (lastError !== "") return "Sync problem"
        if (lastSync === "") return "Not synced yet"
        const mins = Math.round((now - new Date(lastSync)) / 60000)
        return mins < 1 ? "Synced just now" : mins < 60 ? "Synced " + mins + " min ago"
             : "Synced " + Math.round(mins / 60) + " h ago"
    }

    // ---- Automatic sync ----
    Timer {
        interval: 15 * 60 * 1000
        running: root.signedIn
        repeat: true
        triggeredOnStart: false
        onTriggered: root.sync()
    }
    Timer {
        interval: 10 * 1000             // shortly after the shell starts
        running: true
        onTriggered: root.sync()
    }
    Connections {
        target: Networking
        function onConnectivityChanged() {
            if (Networking.connectivity === NetworkConnectivity.Full && (root.offline || root.pending > 0))
                root.sync()
        }
    }

    FileView {
        id: cacheFile
        path: root.stateDir + "/cache.json"
        watchChanges: true
        printErrors: false              // missing until the first sign-in
        onFileChanged: reload()
    }
}
