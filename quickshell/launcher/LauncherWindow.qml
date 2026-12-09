pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import "../theme"

// The launcher window itself. With no anchors set, a layer-shell window is
// centered on its screen.
PanelWindow {
    id: win

    signal dismissed()

    property int currentTab: 0
    readonly property var tabNames: [" Search", "󰀻 Apps", "󱓥 Clipboard", " System"]

    // The tab that receives Up/Down/Enter.
    readonly property var activeTab: currentTab === 0 ? search
                                   : currentTab === 1 ? apps
                                   : currentTab === 2 ? clipboard
                                   : system

    implicitWidth: 640
    implicitHeight: 460
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore

    WlrLayershell.namespace: "cosmic-launcher"
    WlrLayershell.layer: WlrLayer.Overlay
    // Exclusive: the launcher gets the keyboard until it closes.
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

    // Clicking anywhere outside the launcher closes it.
    HyprlandFocusGrab {
        active: true
        windows: [win]
        onCleared: win.dismissed()
    }

    function cycleTab(step) {
        currentTab = (currentTab + step + tabNames.length) % tabNames.length
    }

    // All keys are handled here, while focus stays in the search box.
    function handleKey(event) {
        // A System tab panel (e.g. the display picker) gets the keys first.
        if (activeTab === system && system.inPanel && event.key !== Qt.Key_Escape
                && event.key !== Qt.Key_Tab && event.key !== Qt.Key_Backtab
                && system.handlePanelKey(event)) {
            event.accepted = true
            return
        }

        switch (event.key) {
        case Qt.Key_Escape:
            // Escape closes an open System panel first, then the launcher.
            if (!(activeTab === system && system.back())) dismissed()
            event.accepted = true
            return
        case Qt.Key_Tab:
            cycleTab(1)
            event.accepted = true
            return
        case Qt.Key_Backtab:            // Shift+Tab
            cycleTab(-1)
            event.accepted = true
            return
        case Qt.Key_Down:
            if (activeTab) activeTab.move(1)
            event.accepted = true
            return
        case Qt.Key_Up:
            if (activeTab) activeTab.move(-1)
            event.accepted = true
            return
        case Qt.Key_Return:
        case Qt.Key_Enter:
            if (activeTab) activeTab.activateCurrent()
            event.accepted = true
            return
        }
    }

    Rectangle {
        anchors.fill: parent
        radius: Theme.barRadius
        color: Theme.bgPrimary
        border.width: 2
        border.color: Theme.highlightBlue

        Column {
            anchors.fill: parent
            anchors.margins: Theme.horizontalPadding
            spacing: Theme.barSpacing

            // Search bar -------------------------------------------------
            Rectangle {
                id: searchBar
                width: parent.width
                height: 44
                radius: Theme.barRadius
                color: Theme.bgSecondary
                border.width: 2
                border.color: Theme.highlightBlue
                Text {
                    id: searchGlyph
                    anchors.left: parent.left
                    anchors.leftMargin: 16
                    anchors.verticalCenter: parent.verticalCenter
                    text: "\uf002"
                    color: Theme.textPrimary
                    font.family: Theme.fontFamily
                    font.pointSize: Theme.fontSizeLarge
                }

                TextInput {
                    id: input
                    anchors.left: searchGlyph.right
                    anchors.leftMargin: 12
                    anchors.right: parent.right
                    anchors.rightMargin: 16
                    anchors.verticalCenter: parent.verticalCenter
                    clip: true
                    focus: true
                    color: Theme.textPrimary
                    selectionColor: Theme.selectionBg
                    selectedTextColor: Theme.selectionFg
                    font.family: Theme.fontFamily
                    font.pointSize: Theme.fontSizeLarge

                    Component.onCompleted: forceActiveFocus()
                    Keys.onPressed: event => win.handleKey(event)

                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        visible: input.text === ""
                        text: ["Search...", "Filter apps...", "Filter clipboard history...", "Filter settings..."][win.currentTab]
                        color: Theme.textBg
                        font: input.font
                    }
                }
            }

            // Tab row ----------------------------------------------------
            Row {
                id: tabRow
                width: parent.width
                spacing: Theme.barSpacing

                Repeater {
                    model: win.tabNames

                    delegate: Item {
                        id: tabItem

                        required property var modelData
                        required property int index
                        readonly property bool active: win.currentTab === index

                        width: (tabRow.width - tabRow.spacing * (win.tabNames.length - 1)) / win.tabNames.length
                        height: 32

                        Text {
                            anchors.centerIn: parent
                            text: tabItem.modelData
                            color: tabItem.active ? Theme.highlightOrange : Theme.highlightGray
                            font.family: Theme.fontFamily
                            font.pointSize: Theme.fontSizePrimary
                            font.bold: tabItem.active
                        }

                        Rectangle {
                            anchors.bottom: parent.bottom
                            width: parent.width
                            height: 4
                            visible: tabItem.active
                            color: Theme.highlightOrange
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                win.currentTab = tabItem.index
                                input.forceActiveFocus()
                            }
                        }
                    }
                }
            }

            // Tab content ------------------------------------------------
            Item {
                width: parent.width
                height: parent.height - searchBar.height - tabRow.height - parent.spacing * 2

                SearchTab {
                    id: search
                    anchors.fill: parent
                    visible: win.currentTab === 0
                    query: input.text
                    onLaunched: win.dismissed()
                }

                AppsTab {
                    id: apps
                    anchors.fill: parent
                    visible: win.currentTab === 1
                    query: input.text
                    onLaunched: win.dismissed()
                }

                ClipboardTab {
                    id: clipboard
                    anchors.fill: parent
                    visible: win.currentTab === 2
                    query: input.text
                    onLaunched: win.dismissed()
                }

                SystemTab {
                    id: system
                    anchors.fill: parent
                    visible: win.currentTab === 3
                    query: input.text
                    onLaunched: win.dismissed()
                }
            }
        }
    }
}
