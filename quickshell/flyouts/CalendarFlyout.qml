pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import "../theme"
import "../services"
import "common"

// Calendar flyout (click the clock).
//
//   [Month][Agenda]      5 December 2026        [sync] [settings]
//   Month:  calendar grid          | events (all, or the clicked day) + Add event
//   Agenda: upcoming events + Add  | todos (check off) + Add todo
//
// Events and todos come from a CalDAV server via CalendarService (works
// offline from the cache). Without an account it's a plain calendar.
Item {
    id: root

    implicitWidth: 820
    implicitHeight: 500

    // Season colors for month names.
    function seasonColor(month) {
        if (month === 11 || month <= 1) return Theme.accentBlue      // Dec-Feb
        if (month <= 4) return Theme.accentAqua                      // Mar-May
        if (month <= 7) return Theme.accentGreen                     // Jun-Aug
        return Theme.accentOrange                                    // Sep-Nov
    }

    readonly property var monthNames: ["January", "February", "March", "April", "May", "June", "July",
                                       "August", "September", "October", "November", "December"]

    property string mode: "month"           // "month" | "agenda"
    property bool settingsOpen: false
    property string form: ""                // "" | "event" | "todo"

    // Today, kept current while the flyout is open.
    property date today: new Date()
    Timer { interval: 60000; running: true; repeat: true; onTriggered: root.today = new Date() }

    // Month shown in the grid, and the clicked day (null = whole list).
    property int viewYear: today.getFullYear()
    property int viewMonth: today.getMonth()
    property var selectedDay: null

    function sameDay(a, b) {
        return a && b && a.getFullYear() === b.getFullYear() && a.getMonth() === b.getMonth() && a.getDate() === b.getDate()
    }
    function shiftMonth(step) {
        const d = new Date(viewYear, viewMonth + step, 1)
        viewYear = d.getFullYear()
        viewMonth = d.getMonth()
        selectedDay = null
    }
    function pad(n) { return String(n).padStart(2, "0") }
    function timeText(d) { return pad(d.getHours()) + ":" + pad(d.getMinutes()) }
    function whenText(e) {
        if (e.allDay) return "All day"
        const s = CalendarService.startOf(e), en = CalendarService.endOf(e)
        return timeText(s) + (en > s ? "–" + timeText(en) : "")
    }
    function dayTitle(d) {
        return d.toLocaleDateString(Qt.locale(), "ddd d MMMM")
    }

    // Events for the month view's list: the clicked day, or the rest of the
    // shown month (from today if it's the current month).
    readonly property var monthListEvents: {
        if (selectedDay) return CalendarService.eventsOn(selectedDay)
        const first = new Date(viewYear, viewMonth, 1)
        const from = (viewYear === today.getFullYear() && viewMonth === today.getMonth())
            ? new Date(today.getFullYear(), today.getMonth(), today.getDate()) : first
        const to = new Date(viewYear, viewMonth + 1, 1)
        return CalendarService.events.filter(e => CalendarService.endOf(e) > from && CalendarService.startOf(e) < to)
    }

    // Agenda: the next 30 days, as rows with day headings.
    readonly property var agendaRows: {
        const from = new Date(today.getFullYear(), today.getMonth(), today.getDate())
        const rows = []
        for (let i = 0; i < 30; i++) {
            const d = new Date(from.getFullYear(), from.getMonth(), from.getDate() + i)
            const evs = CalendarService.eventsOn(d)
            if (evs.length === 0) continue
            rows.push({ heading: i === 0 ? "Today" : i === 1 ? "Tomorrow" : dayTitle(d) })
            for (const e of evs) rows.push({ event: e })
        }
        return rows
    }

    // Todos: open ones first (by due date), then done ones.
    readonly property var sortedTodos: CalendarService.todos.slice().sort((a, b) =>
        (a.completed - b.completed) || ((a.due || "9999") < (b.due || "9999") ? -1 : (a.due || "9999") > (b.due || "9999") ? 1 : 0)
        || a.summary.localeCompare(b.summary))

    // ------------------------------------------------------------------------------
    // Header
    // ------------------------------------------------------------------------------
    Item {
        id: header
        width: parent.width
        height: 44

        Row {
            id: modeToggle
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            spacing: 4

            ModeButton { glyph: "󰃭"; label: "Month"; mode: "month" }
            ModeButton { glyph: "󰕰"; label: "Agenda"; mode: "agenda" }
        }

        // ## Day Month Year ##
        Row {
            anchors.centerIn: parent
            spacing: 10

            Text {
                text: root.today.getDate()
                color: Theme.textPrimary
                font.family: Theme.fontFamily
                font.pointSize: Theme.fontSizeHeader
                font.bold: true
            }
            Text {
                text: root.monthNames[root.today.getMonth()]
                color: root.seasonColor(root.today.getMonth())
                font.family: Theme.fontFamily
                font.pointSize: Theme.fontSizeHeader
                font.bold: true
            }
            Text {
                text: root.today.getFullYear()
                color: Theme.textPrimary
                font.family: Theme.fontFamily
                font.pointSize: Theme.fontSizeHeader
                font.bold: true
            }
        }

        Row {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: 6

            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: CalendarService.statusText(root.today)
                color: CalendarService.lastError !== "" && !CalendarService.busy ? Theme.highlightOrange : Theme.textBg
                font.family: Theme.fontFamily
                font.pointSize: Theme.fontSizeSmall
            }

            IconButton {
                id: syncButton
                glyph: "󰑐"
                enabled: CalendarService.signedIn && !CalendarService.busy
                onClicked: CalendarService.sync()
            }

            IconButton {
                glyph: "󰒓"
                active: root.settingsOpen
                onClicked: { root.settingsOpen = !root.settingsOpen; root.form = "" }
            }
        }

        // Spin the sync glyph while syncing.
        RotationAnimation {
            target: syncButton
            property: "glyphRotation"
            from: 0; to: 360
            duration: 900
            loops: Animation.Infinite
            running: CalendarService.busy
            onStopped: syncButton.glyphRotation = 0
        }
    }

    // ------------------------------------------------------------------------------
    // Body
    // ------------------------------------------------------------------------------
    Item {
        id: body
        anchors.top: header.bottom
        anchors.topMargin: 12
        anchors.bottom: parent.bottom
        width: parent.width

        readonly property int leftWidth: root.mode === "month" ? 440 : (width - 16) / 2

        // Left column -------------------------------------------------------------
        Item {
            id: leftCol
            visible: !root.settingsOpen
            width: body.leftWidth
            height: parent.height

            // Month grid
            Column {
                visible: root.mode === "month"
                anchors.fill: parent
                spacing: 8

                Item {
                    width: parent.width
                    height: 32

                    IconButton { anchors.left: parent.left; glyph: "󰅁"; onClicked: root.shiftMonth(-1) }

                    Row {
                        anchors.centerIn: parent
                        spacing: 8
                        Text {
                            text: root.monthNames[root.viewMonth]
                            color: root.seasonColor(root.viewMonth)
                            font.family: Theme.fontFamily
                            font.pointSize: Theme.fontSizeLarge
                            font.bold: true
                        }
                        Text {
                            text: root.viewYear
                            color: Theme.textSecondary
                            font.family: Theme.fontFamily
                            font.pointSize: Theme.fontSizeLarge
                        }
                    }

                    Row {
                        anchors.right: parent.right
                        spacing: 4
                        TextButton {
                            text: "Today"
                            visible: root.viewYear !== root.today.getFullYear() || root.viewMonth !== root.today.getMonth()
                            onClicked: { root.viewYear = root.today.getFullYear(); root.viewMonth = root.today.getMonth(); root.selectedDay = null }
                        }
                        IconButton { glyph: "󰅂"; onClicked: root.shiftMonth(1) }
                    }
                }

                MonthGrid { width: parent.width; height: parent.height - 40 }
            }

            // Agenda: upcoming events
            EventList {
                visible: root.mode === "agenda"
                anchors.fill: parent
                title: "Upcoming"
                rows: root.agendaRows
                emptyText: CalendarService.signedIn ? "Nothing in the next 30 days" : root.connectHint
            }
        }

        // Right column ------------------------------------------------------------
        Item {
            id: rightCol
            visible: !root.settingsOpen
            anchors.left: leftCol.right
            anchors.leftMargin: 16
            anchors.right: parent.right
            height: parent.height

            EventList {
                visible: root.mode === "month"
                anchors.fill: parent
                title: root.selectedDay ? root.dayTitle(root.selectedDay)
                     : (root.viewYear === root.today.getFullYear() && root.viewMonth === root.today.getMonth())
                       ? "Rest of " + root.monthNames[root.viewMonth] : root.monthNames[root.viewMonth]
                showClear: root.selectedDay !== null
                rows: root.monthListEvents.map(e => ({ event: e, showDate: root.selectedDay === null }))
                emptyText: !CalendarService.signedIn ? root.connectHint
                         : root.selectedDay ? "No events this day" : "No events"
            }

            TodoList {
                visible: root.mode === "agenda"
                anchors.fill: parent
            }
        }

        // Add event / add todo form, over the column it belongs to.
        Rectangle {
            visible: root.form !== "" && !root.settingsOpen
            x: root.form === "todo" || root.mode === "month" ? rightCol.x : 0
            width: root.form === "todo" || root.mode === "month" ? rightCol.width : leftCol.width
            height: parent.height
            color: Theme.bgSecondary
            radius: Theme.barButtonRadius

            Loader {
                anchors.fill: parent
                anchors.margins: 12
                active: parent.visible
                sourceComponent: root.form === "event" ? eventForm : todoForm
            }
        }

        Settings {
            visible: root.settingsOpen
            anchors.fill: parent
        }
    }

    readonly property string connectHint: "Connect a CalDAV calendar in settings ⚙ to see events"

    // ==============================================================================
    // Components
    // ==============================================================================

    // Month / Agenda toggle button.
    component ModeButton: Rectangle {
        id: mb
        property string glyph
        property string label
        property string mode
        readonly property bool active: root.mode === mode
        width: mbRow.implicitWidth + 24
        height: 34
        radius: Theme.barButtonRadius
        color: mbMouse.containsMouse ? Theme.highlightBlue : active ? Theme.accentBlue : Theme.bgSecondary

        Row {
            id: mbRow
            anchors.centerIn: parent
            spacing: 6
            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: mb.glyph
                color: mb.active || mbMouse.containsMouse ? Theme.bgPrimary : Theme.textSecondary
                font.family: Theme.fontFamilyAlt
                font.pointSize: Theme.fontSizePrimary
            }
            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: mb.label
                color: mb.active || mbMouse.containsMouse ? Theme.bgPrimary : Theme.textSecondary
                font.family: Theme.fontFamily
                font.pointSize: Theme.fontSizePrimary
                font.bold: mb.active
            }
        }
        MouseArea {
            id: mbMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: { root.mode = mb.mode; root.form = ""; root.settingsOpen = false }
        }
    }

    // Square glyph button.
    component IconButton: Rectangle {
        id: ib
        property string glyph
        property bool active: false
        property real glyphRotation: 0
        signal clicked()
        width: 34
        height: 34
        radius: Theme.barButtonRadius
        opacity: enabled ? 1 : 0.5
        color: ibMouse.containsMouse && enabled ? Theme.highlightBlue : active ? Theme.accentBlue : Theme.bgSecondary
        Text {
            anchors.centerIn: parent
            text: ib.glyph
            rotation: ib.glyphRotation
            color: (ibMouse.containsMouse && ib.enabled) || ib.active ? Theme.bgPrimary : Theme.textPrimary
            font.family: Theme.fontFamilyAlt
            font.pointSize: Theme.fontSizeLarge
        }
        MouseArea {
            id: ibMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: if (ib.enabled) ib.clicked()
        }
    }

    // Text button (Today, Save, Cancel, chips...).
    component TextButton: Rectangle {
        id: tb
        property string text
        property bool active: false
        property bool primary: false
        property color dot: "transparent"   // calendar colour, for calendar chips
        readonly property bool hasDot: dot.a > 0
        signal clicked()
        width: tbText.implicitWidth + 20 + (hasDot ? 14 : 0)
        height: 30
        radius: Theme.barButtonRadius
        opacity: enabled ? 1 : 0.5
        color: tbMouse.containsMouse && enabled ? Theme.highlightBlue
             : active || primary ? Theme.accentBlue : Theme.bgModule
        Rectangle {
            visible: tb.hasDot
            width: 8; height: 8; radius: 4
            anchors.verticalCenter: parent.verticalCenter
            x: 10
            color: tb.dot
            border.width: 1
            border.color: Theme.bgPrimary
        }
        Text {
            id: tbText
            anchors.verticalCenter: parent.verticalCenter
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.horizontalCenterOffset: tb.hasDot ? 7 : 0
            text: tb.text
            color: (tbMouse.containsMouse && tb.enabled) || tb.active || tb.primary ? Theme.bgPrimary : Theme.textPrimary
            font.family: Theme.fontFamily
            font.pointSize: Theme.fontSizeSmall
            font.bold: tb.active || tb.primary
        }
        MouseArea {
            id: tbMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: if (tb.enabled) tb.clicked()
        }
    }

    // Wide button stuck to the bottom of a list ("+ Add event").
    component AddButton: Rectangle {
        id: ab
        property string text
        signal clicked()
        height: 36
        radius: Theme.barButtonRadius
        opacity: enabled ? 1 : 0.5
        color: abMouse.containsMouse && enabled ? Theme.highlightBlue : Theme.accentBlue
        Text {
            anchors.centerIn: parent
            text: "󰐕  " + ab.text
            color: Theme.bgPrimary
            font.family: Theme.fontFamilyAlt
            font.pointSize: Theme.fontSizePrimary
            font.bold: true
        }
        MouseArea {
            id: abMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: if (ab.enabled) ab.clicked()
        }
    }

    // The month grid with event dots.
    component MonthGrid: Item {
        id: grid
        // Week starts on the locale's first day.
        readonly property int firstDow: Qt.locale().firstDayOfWeek % 7
        readonly property var first: new Date(root.viewYear, root.viewMonth, 1)
        readonly property int lead: (first.getDay() - firstDow + 7) % 7
        readonly property real cellW: width / 7
        readonly property real cellH: (height - 24) / 6

        Row {
            id: dow
            width: parent.width
            Repeater {
                model: 7
                Text {
                    required property int index
                    width: grid.cellW
                    height: 24
                    horizontalAlignment: Text.AlignHCenter
                    text: Qt.locale().dayName((grid.firstDow + index) % 7, Locale.ShortFormat)
                    color: Theme.textBg
                    font.family: Theme.fontFamily
                    font.pointSize: Theme.fontSizeSmall
                }
            }
        }

        Grid {
            anchors.top: dow.bottom
            columns: 7
            Repeater {
                model: 42
                delegate: Rectangle {
                    id: cell
                    required property int index
                    readonly property date day: new Date(root.viewYear, root.viewMonth, 1 - grid.lead + index)
                    readonly property bool inMonth: day.getMonth() === root.viewMonth
                    readonly property bool isToday: root.sameDay(day, root.today)
                    readonly property bool isSelected: root.sameDay(day, root.selectedDay)
                    readonly property var dayEvents: CalendarService.eventsOn(day)
                    readonly property bool hovered: cellMouse.containsMouse

                    width: grid.cellW
                    height: grid.cellH
                    radius: Theme.barButtonRadius
                    color: hovered ? Theme.highlightBlue : isSelected ? Theme.bgModule : "transparent"
                    border.width: isToday ? 2 : 0
                    border.color: Theme.accentBlue

                    Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        anchors.top: parent.top
                        anchors.topMargin: 6
                        text: cell.day.getDate()
                        color: cell.hovered ? Theme.bgPrimary
                             : cell.isToday ? Theme.accentBlue
                             : cell.inMonth ? Theme.textPrimary : Theme.textBg
                        opacity: cell.inMonth || cell.hovered ? 1 : 0.5
                        font.family: Theme.fontFamily
                        font.pointSize: Theme.fontSizePrimary
                        font.bold: cell.isToday || cell.isSelected
                    }

                    // One dot per event in its calendar's color (up to 5, then "+").
                    Row {
                        anchors.horizontalCenter: parent.horizontalCenter
                        anchors.bottom: parent.bottom
                        anchors.bottomMargin: 6
                        spacing: 3
                        Repeater {
                            model: cell.dayEvents.slice(0, 5)
                            Rectangle {
                                required property var modelData
                                width: 6; height: 6; radius: 3
                                anchors.verticalCenter: parent.verticalCenter
                                color: CalendarService.colorOf(modelData.calendar, Theme.accentBlue)
                                opacity: cell.inMonth ? 1 : 0.5
                            }
                        }
                        Text {
                            visible: cell.dayEvents.length > 5
                            text: "+"
                            color: cell.hovered ? Theme.bgPrimary : Theme.textSecondary
                            font.family: Theme.fontFamily
                            font.pointSize: Theme.fontSizeSmall - 2
                        }
                    }

                    MouseArea {
                        id: cellMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            // Clicking the selected day again shows the whole list.
                            root.selectedDay = cell.isSelected ? null : cell.day
                            if (!cell.inMonth) { root.viewYear = cell.day.getFullYear(); root.viewMonth = cell.day.getMonth(); root.selectedDay = cell.day }
                        }
                    }
                }
            }
        }
    }

    // A scrollable list of events (rows: {event, showDate} or {heading}) with a
    // sticky "Add event" button.
    component EventList: Item {
        id: el
        property string title
        property bool showClear: false
        property var rows: []
        property string emptyText

        Item {
            id: elHead
            width: parent.width
            height: 30
            Text {
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                text: el.title
                color: Theme.textPrimary
                font.family: Theme.fontFamily
                font.pointSize: Theme.fontSizePrimary
                font.bold: true
            }
            TextButton {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                visible: el.showClear
                text: "Show all"
                onClicked: root.selectedDay = null
            }
        }

        ListView {
            id: elList
            anchors.top: elHead.bottom
            anchors.topMargin: 4
            anchors.bottom: elAdd.top
            anchors.bottomMargin: 8
            width: parent.width
            clip: true
            spacing: 6
            boundsBehavior: Flickable.StopAtBounds
            model: el.rows

            delegate: Loader {
                id: rowLoader
                required property var modelData
                width: elList.width
                sourceComponent: modelData.heading !== undefined ? headingRow : eventRow

                Component {
                    id: headingRow
                    Text {
                        topPadding: 6
                        text: rowLoader.modelData.heading
                        color: Theme.textBg
                        font.family: Theme.fontFamily
                        font.pointSize: Theme.fontSizeSmall
                        font.bold: true
                        font.letterSpacing: 1
                    }
                }

                Component {
                    id: eventRow
                    Rectangle {
                        readonly property var e: rowLoader.modelData.event
                        height: evCol.implicitHeight + 14
                        radius: Theme.barButtonRadius
                        color: evMouse.containsMouse ? Theme.highlightBlue : Theme.bgSecondary

                        Rectangle {
                            id: evBar
                            x: 0; width: 4; height: parent.height
                            radius: 2
                            color: CalendarService.colorOf(parent.e.calendar, Theme.accentBlue)
                        }
                        Column {
                            id: evCol
                            x: 14
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width - 24
                            spacing: 2
                            Text {
                                width: parent.width
                                elide: Text.ElideRight
                                text: parent.parent.e.summary + (parent.parent.e.pending ? "  · not synced" : "")
                                color: evMouse.containsMouse ? Theme.bgPrimary : Theme.textPrimary
                                font.family: Theme.fontFamily
                                font.pointSize: Theme.fontSizePrimary
                            }
                            Text {
                                width: parent.width
                                elide: Text.ElideRight
                                readonly property var ev: parent.parent.e
                                text: (rowLoader.modelData.showDate ? root.dayTitle(CalendarService.startOf(ev)) + "  ·  " : "")
                                      + root.whenText(ev) + (ev.location ? "  ·  " + ev.location : "")
                                color: evMouse.containsMouse ? Theme.bgPrimary : Theme.textBg
                                font.family: Theme.fontFamily
                                font.pointSize: Theme.fontSizeSmall
                            }
                        }
                        MouseArea { id: evMouse; anchors.fill: parent; hoverEnabled: true }
                    }
                }
            }
        }

        Text {
            anchors.centerIn: elList
            width: elList.width - 20
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            visible: el.rows.length === 0
            text: el.emptyText
            color: Theme.textBg
            font.family: Theme.fontFamily
            font.pointSize: Theme.fontSizeSmall
        }

        AddButton {
            id: elAdd
            anchors.bottom: parent.bottom
            width: parent.width
            text: "Add event"
            enabled: CalendarService.signedIn
            onClicked: root.form = "event"
        }
    }

    // Todos with checkboxes and a sticky "Add todo" button.
    component TodoList: Item {
        Text {
            id: tlHead
            height: 30
            verticalAlignment: Text.AlignVCenter
            text: "Todos"
            color: Theme.textPrimary
            font.family: Theme.fontFamily
            font.pointSize: Theme.fontSizePrimary
            font.bold: true
        }

        ListView {
            id: tlList
            anchors.top: tlHead.bottom
            anchors.topMargin: 4
            anchors.bottom: tlAdd.top
            anchors.bottomMargin: 8
            width: parent.width
            clip: true
            spacing: 6
            boundsBehavior: Flickable.StopAtBounds
            model: root.sortedTodos

            delegate: Rectangle {
                id: todoRow
                required property var modelData
                readonly property bool overdue: !modelData.completed && modelData.due !== ""
                                                && CalendarService.parseWhen(modelData.due, modelData.dueAllDay)
                                                   < new Date(root.today.getFullYear(), root.today.getMonth(), root.today.getDate())
                width: tlList.width
                height: Math.max(40, todoCol.implicitHeight + 14)
                radius: Theme.barButtonRadius
                color: todoMouse.containsMouse ? Theme.highlightBlue : Theme.bgSecondary

                Text {
                    id: check
                    x: 12
                    anchors.verticalCenter: parent.verticalCenter
                    text: todoRow.modelData.completed ? "󰄵" : "󰄱"
                    color: todoMouse.containsMouse ? Theme.bgPrimary
                         : todoRow.modelData.completed ? Theme.accentGreen
                         : CalendarService.colorOf(todoRow.modelData.calendar, Theme.textPrimary)
                    font.family: Theme.fontFamilyAlt
                    font.pointSize: Theme.fontSizeLarge
                }
                Column {
                    id: todoCol
                    anchors.left: check.right
                    anchors.leftMargin: 10
                    anchors.right: parent.right
                    anchors.rightMargin: 10
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 2
                    Text {
                        width: parent.width
                        elide: Text.ElideRight
                        text: todoRow.modelData.summary + (todoRow.modelData.pending ? "  · not synced" : "")
                        font.strikeout: todoRow.modelData.completed
                        color: todoMouse.containsMouse ? Theme.bgPrimary
                             : todoRow.modelData.completed ? Theme.textBg : Theme.textPrimary
                        font.family: Theme.fontFamily
                        font.pointSize: Theme.fontSizePrimary
                    }
                    Text {
                        visible: todoRow.modelData.due !== ""
                        text: "Due " + root.dayTitle(CalendarService.parseWhen(todoRow.modelData.due, todoRow.modelData.dueAllDay))
                        color: todoMouse.containsMouse ? Theme.bgPrimary
                             : todoRow.overdue ? Theme.highlightRed : Theme.textBg
                        font.family: Theme.fontFamily
                        font.pointSize: Theme.fontSizeSmall
                    }
                }
                MouseArea {
                    id: todoMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: CalendarService.setTodo(todoRow.modelData.href, !todoRow.modelData.completed)
                }
            }
        }

        Text {
            anchors.centerIn: tlList
            width: tlList.width - 20
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            visible: root.sortedTodos.length === 0
            text: CalendarService.signedIn ? "No todos" : "Connect a CalDAV calendar in settings ⚙ to see todos"
            color: Theme.textBg
            font.family: Theme.fontFamily
            font.pointSize: Theme.fontSizeSmall
        }

        AddButton {
            id: tlAdd
            anchors.bottom: parent.bottom
            width: parent.width
            text: "Add todo"
            enabled: CalendarService.signedIn
            onClicked: root.form = "todo"
        }
    }

    // Calendar chooser chips for the forms and settings.
    component CalendarChips: Flow {
        id: chips
        property string kind            // "events" | "todos"
        property string current
        signal picked(string href)
        spacing: 6
        Repeater {
            model: CalendarService.calendars.filter(c => c[chips.kind])
            delegate: TextButton {
                required property var modelData
                text: modelData.name
                dot: modelData.color || Theme.textBg
                active: chips.current === modelData.href
                onClicked: chips.picked(modelData.href)
            }
        }
    }

    component FieldLabel: Text {
        color: Theme.textBg
        font.family: Theme.fontFamily
        font.pointSize: Theme.fontSizeSmall
    }

    // Add event form.
    Component {
        id: eventForm
        Flickable {
            id: ef
            clip: true
            contentHeight: efCol.implicitHeight
            boundsBehavior: Flickable.StopAtBounds
            property bool allDay: false
            property string calendar: CalendarService.defaults.events
            property string problem: ""

            function save() {
                const date = efDate.text.trim(), start = efStart.text.trim(), end = efEnd.text.trim()
                if (efTitle.text.trim() === "") { problem = "Give the event a title"; return }
                if (!/^\d{4}-\d{2}-\d{2}$/.test(date)) { problem = "Date: use YYYY-MM-DD"; return }
                if (!allDay && !/^\d{1,2}:\d{2}$/.test(start)) { problem = "Start: use HH:MM (24-hour)"; return }
                if (!allDay && end !== "" && !/^\d{1,2}:\d{2}$/.test(end)) { problem = "End: use HH:MM (24-hour)"; return }
                CalendarService.addEvent({ summary: efTitle.text.trim(), date: date, start: allDay ? "" : start,
                                           end: allDay ? "" : end, location: efLoc.text.trim(), calendar: calendar })
                root.form = ""
            }

            Column {
                id: efCol
                width: ef.width
                spacing: 8

                Text { text: "New event"; color: Theme.textPrimary; font.family: Theme.fontFamily; font.pointSize: Theme.fontSizeLarge; font.bold: true }
                InputField { id: efTitle; width: parent.width; placeholder: "Title"; onAccepted: ef.save(); Component.onCompleted: focusInput() }
                FieldLabel { text: "Date" }
                InputField {
                    id: efDate; width: parent.width; placeholder: "YYYY-MM-DD"; onAccepted: ef.save()
                    text: CalendarService.dayKey(root.selectedDay ?? root.today)
                }
                Row {
                    spacing: 8
                    ToggleSwitch { checked: ef.allDay; onToggled: ef.allDay = !ef.allDay }
                    FieldLabel { text: "All day"; anchors.verticalCenter: parent.verticalCenter }
                }
                Row {
                    visible: !ef.allDay
                    width: parent.width
                    spacing: 8
                    InputField { id: efStart; width: (parent.width - 8) / 2; placeholder: "Start HH:MM"; onAccepted: ef.save() }
                    InputField { id: efEnd; width: (parent.width - 8) / 2; placeholder: "End HH:MM"; onAccepted: ef.save() }
                }
                InputField { id: efLoc; width: parent.width; placeholder: "Location (optional)"; onAccepted: ef.save() }
                FieldLabel { text: "Calendar" }
                CalendarChips { width: parent.width; kind: "events"; current: ef.calendar; onPicked: href => ef.calendar = href }
                Text {
                    visible: ef.problem !== ""
                    width: parent.width; wrapMode: Text.Wrap
                    text: ef.problem; color: Theme.highlightRed
                    font.family: Theme.fontFamily; font.pointSize: Theme.fontSizeSmall
                }
                Row {
                    spacing: 8
                    TextButton { text: "Save"; primary: true; onClicked: ef.save() }
                    TextButton { text: "Cancel"; onClicked: root.form = "" }
                }
            }
        }
    }

    // Add todo form.
    Component {
        id: todoForm
        Flickable {
            id: tf
            clip: true
            contentHeight: tfCol.implicitHeight
            boundsBehavior: Flickable.StopAtBounds
            property string calendar: CalendarService.defaults.todos
            property string problem: ""

            function save() {
                const due = tfDue.text.trim()
                if (tfTitle.text.trim() === "") { problem = "Give the todo a title"; return }
                if (due !== "" && !/^\d{4}-\d{2}-\d{2}$/.test(due)) { problem = "Due: use YYYY-MM-DD"; return }
                CalendarService.addTodo({ summary: tfTitle.text.trim(), due: due, calendar: calendar })
                root.form = ""
            }

            Column {
                id: tfCol
                width: tf.width
                spacing: 8

                Text { text: "New todo"; color: Theme.textPrimary; font.family: Theme.fontFamily; font.pointSize: Theme.fontSizeLarge; font.bold: true }
                InputField { id: tfTitle; width: parent.width; placeholder: "Title"; onAccepted: tf.save(); Component.onCompleted: focusInput() }
                FieldLabel { text: "Due (optional)" }
                InputField { id: tfDue; width: parent.width; placeholder: "YYYY-MM-DD"; onAccepted: tf.save() }
                FieldLabel { text: "List" }
                CalendarChips { width: parent.width; kind: "todos"; current: tf.calendar; onPicked: href => tf.calendar = href }
                Text {
                    visible: tf.problem !== ""
                    width: parent.width; wrapMode: Text.Wrap
                    text: tf.problem; color: Theme.highlightRed
                    font.family: Theme.fontFamily; font.pointSize: Theme.fontSizeSmall
                }
                Row {
                    spacing: 8
                    TextButton { text: "Save"; primary: true; onClicked: tf.save() }
                    TextButton { text: "Cancel"; onClicked: root.form = "" }
                }
            }
        }
    }

    // Settings: CalDAV server and login, default calendars.
    component Settings: Flickable {
        id: st
        clip: true
        contentHeight: stCol.implicitHeight
        boundsBehavior: Flickable.StopAtBounds
        property bool signingIn: false

        Connections {
            target: CalendarService
            function onFinished(command, ok) {
                if (command === "login") {
                    st.signingIn = false
                    if (ok) stPass.text = ""
                }
            }
        }

        Column {
            id: stCol
            width: Math.min(st.width, 480)
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: 8

            Text { text: "Calendar account"; color: Theme.textPrimary; font.family: Theme.fontFamily; font.pointSize: Theme.fontSizeLarge; font.bold: true }

            // Signed in -------------------------------------------------------
            Column {
                visible: CalendarService.signedIn
                width: parent.width
                spacing: 8

                Text {
                    width: parent.width; wrapMode: Text.Wrap
                    text: "Signed in as " + CalendarService.username + " at " + CalendarService.serverUrl
                    color: Theme.textSecondary; font.family: Theme.fontFamily; font.pointSize: Theme.fontSizePrimary
                }
                FieldLabel { text: "New events go to" }
                CalendarChips {
                    width: parent.width; kind: "events"; current: CalendarService.defaults.events
                    onPicked: href => CalendarService.setDefaults(href, "")
                }
                FieldLabel { text: "New todos go to" }
                CalendarChips {
                    width: parent.width; kind: "todos"; current: CalendarService.defaults.todos
                    onPicked: href => CalendarService.setDefaults("", href)
                }
                Text {
                    visible: CalendarService.lastError !== ""
                    width: parent.width; wrapMode: Text.Wrap
                    text: "Last sync: " + CalendarService.lastError
                    color: Theme.highlightOrange; font.family: Theme.fontFamily; font.pointSize: Theme.fontSizeSmall
                }
                TextButton { text: "Sign out"; onClicked: CalendarService.logout() }
            }

            // Sign in ----------------------------------------------------------
            Column {
                visible: !CalendarService.signedIn
                width: parent.width
                spacing: 8

                Text {
                    width: parent.width; wrapMode: Text.Wrap
                    text: "Connect a CalDAV server (Radicale, Nextcloud, Baïkal, ...). The address can be the server or your account's CalDAV URL."
                    color: Theme.textBg; font.family: Theme.fontFamily; font.pointSize: Theme.fontSizeSmall
                }
                FieldLabel { text: "Server" }
                InputField { id: stUrl; width: parent.width; placeholder: "https://cal.example.home/"; onAccepted: stUser.focusInput() }
                FieldLabel { text: "Username" }
                InputField { id: stUser; width: parent.width; placeholder: "Username"; onAccepted: stPass.focusInput() }
                FieldLabel { text: "Password" }
                InputField { id: stPass; width: parent.width; password: true; placeholder: "Password"; onAccepted: signIn.clicked() }
                Text {
                    visible: CalendarService.actionError !== "" && !st.signingIn
                    width: parent.width; wrapMode: Text.Wrap
                    text: CalendarService.actionError
                    color: Theme.highlightRed; font.family: Theme.fontFamily; font.pointSize: Theme.fontSizeSmall
                }
                TextButton {
                    id: signIn
                    text: st.signingIn ? "Signing in..." : "Sign in"
                    primary: true
                    enabled: !st.signingIn && stUrl.text.trim() !== "" && stUser.text.trim() !== "" && stPass.text !== ""
                    onClicked: {
                        st.signingIn = true
                        CalendarService.login(stUrl.text.trim(), stUser.text.trim(), stPass.text)
                    }
                }
            }
        }
    }
}
