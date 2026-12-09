pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import "../theme"
import "../services"
import "barTop"
import "barCenter"
import "barBottom"

// One bar per monitor, docked to the left edge. shell.qml creates these with
// Variants over Quickshell.screens, which fills in modelData.
//
// The bar also hosts a single shared flyout. Any item inside the bar can open
// it next to itself without being handed a reference to the bar:
//
//   Text {
//       id: icon
//       Component { id: myFlyout; MyFlyoutContent {} }
//       MouseArea {
//           anchors.fill: parent
//           onClicked: QsWindow.window.toggleFlyout(icon, myFlyout)
//       }
//   }
//
// Clicking the same icon again closes it, clicking another icon moves it, and
// clicking anywhere outside the bar or flyout closes it.
PanelWindow {
    id: bar

    required property ShellScreen modelData
    screen: modelData
    // Fill the bar with the theme background (toggled in the theme flyout).
    property bool barBg: ShellSettings.barBackground

    anchors {
        left: true
        top: true
        bottom: true
    }

    implicitWidth: Theme.barThickness
    // Same translucency as the flyouts: the theme's alphaBarBg.
    color: barBg ? Qt.alpha(Theme.bgPrimary, Theme.alphaBG) : "transparent"

    WlrLayershell.namespace: "pulsar-bar"

    // Bar sections -----------------------------------------------------------
    TopModule {
        anchors.top: parent.top
        anchors.left: parent.left
        screen: bar.modelData
    }

    CenterModule {
        anchors.verticalCenter: parent.verticalCenter
        anchors.left: parent.left
    }

    BottomModule {
        anchors.bottom: parent.bottom
        anchors.left: parent.left
    }

    // Shared flyout ----------------------------------------------------------
    // The icon the flyout is attached to, and what it shows.
    property Item flyoutAnchor: null
    property Component flyoutContent: null
    readonly property bool flyoutOpen: flyout.visible
    // Vertical center of the anchor icon, in screen coordinates.
    property real flyoutCenterY: 0

    function openFlyout(item, content) {
        flyoutAnchor = item
        flyoutContent = content
        flyoutCenterY = item.mapToItem(bar.contentItem, 0, item.height / 2).y
        flyout.visible = true
    }

    function closeFlyout() {
        flyout.visible = false
        flyoutAnchor = null
        flyoutContent = null
    }

    function toggleFlyout(item, content) {
        if (flyout.visible && flyoutAnchor === item) closeFlyout()
        else openFlyout(item, content)
    }

    // The flyout is its own layer-shell window placed just right of the bar,
    // centered on the icon and kept on screen. (A PopupWindow attached to the
    // bar looked the same, but under Hyprland's focus grab clicks inside it
    // counted as outside clicks, so it closed instead of reacting.)
    PanelWindow {
        id: flyout

        visible: false
        screen: bar.screen
        color: "transparent"
        anchors {
            left: true
            top: true
        }
        // Position by margins from the screen's top-left corner, ignoring the
        // bar's reserved space (we place it next to the bar ourselves).
        exclusionMode: ExclusionMode.Ignore
        margins.left: bar.width + Theme.edgeMargin
        margins.top: {
            const h = implicitHeight
            const screenH = bar.height
            const y = bar.flyoutCenterY - h / 2
            return Math.round(Math.max(Theme.edgeMargin, Math.min(screenH - h - Theme.edgeMargin, y)))
        }
        implicitWidth: Math.max(1, frame.implicitWidth)
        implicitHeight: Math.max(1, frame.implicitHeight)

        WlrLayershell.namespace: "pulsar-flyout"
        WlrLayershell.layer: WlrLayer.Top
        // Take the keyboard when clicked (password and PIN boxes).
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.OnDemand

        // However it was hidden (outside click, a button inside it hiding its
        // window), unload the content so e.g. Bluetooth scanning stops.
        onVisibleChanged: if (!visible) {
            bar.flyoutAnchor = null
            bar.flyoutContent = null
        }

        Rectangle {
            id: frame

            anchors.fill: parent
            implicitWidth: loader.implicitWidth + Theme.horizontalPadding * 2
            implicitHeight: loader.implicitHeight + Theme.vertPadding * 2
            radius: Theme.barRadius
            color: Qt.alpha(Theme.bgPrimary, Theme.alphaBG)
            border.width: 2
            border.color: Theme.highlightBlue

            Loader {
                id: loader
                anchors.centerIn: parent
                sourceComponent: bar.flyoutContent
            }
        }
    }

    // Close the flyout on clicks outside it. The bar is part of the grab so its
    // own icons still get clicks (letting them toggle or move the flyout).
    HyprlandFocusGrab {
        active: flyout.visible
        windows: [flyout, bar]
        onCleared: bar.closeFlyout()
    }
}
