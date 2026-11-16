import QtQuick
import Quickshell
import qs.Ui

// Keeps the stock bar off chosen monitors without replacing the bar.
//
// The stock bar builds one panel per screen and puts a copy of every widget in
// each. This widget looks up the panel it lives in (QsWindow.window). If that
// panel's screen is in hideOn, it parks the panel past the screen edge and
// stops it reserving space. That is the same move Omarchy's own bar-hidden
// toggle makes. Method borrowed from wynout.barhide (MIT).
//
// On every other screen the Bindings below never activate, so the stock
// panel's own margins and exclusion stay in charge there.
//
// A newly enabled widget plugin only loads after `omarchy restart shell`.
//
// hideOn can be changed in shell.json: { "id": "alex.hide-bar", "hideOn": ["DP-3"] }

BarWidget {
  id: root
  moduleName: "alex.hide-bar"

  // Takes no room in the bar.
  implicitWidth: 0
  implicitHeight: 0

  readonly property var hideOn: {
    var list = root.settings && Array.isArray(root.settings.hideOn) ? root.settings.hideOn : null
    return list && list.length ? list : ["DP-3"]
  }

  readonly property var hostWindow: QsWindow.window
  readonly property string screenName: hostWindow && hostWindow.screen ? String(hostWindow.screen.name) : ""
  readonly property bool parked: screenName !== "" && hideOn.indexOf(screenName) !== -1

  // In 4.5 the panel spans its whole screen, so park it by its full size.
  readonly property real parkDistance: hostWindow ? Math.max(hostWindow.implicitHeight, hostWindow.implicitWidth, 64) : 0
  readonly property string edge: root.bar && root.bar.position ? String(root.bar.position) : "top"

  // Turned off before teardown so removing the widget puts the panel back.
  property bool teardown: false
  Component.onDestruction: root.teardown = true

  readonly property bool active: root.parked && root.hostWindow !== null && !root.teardown

  Binding {
    target: root.hostWindow
    property: "exclusionMode"
    value: ExclusionMode.Ignore
    when: root.active
    restoreMode: Binding.RestoreBindingOrValue
  }
  Binding {
    target: root.hostWindow
    property: "margins.top"
    value: root.edge === "top" ? -root.parkDistance : 0
    when: root.active
    restoreMode: Binding.RestoreBindingOrValue
  }
  Binding {
    target: root.hostWindow
    property: "margins.bottom"
    value: root.edge === "bottom" ? -root.parkDistance : 0
    when: root.active
    restoreMode: Binding.RestoreBindingOrValue
  }
  Binding {
    target: root.hostWindow
    property: "margins.left"
    value: root.edge === "left" ? -root.parkDistance : 0
    when: root.active
    restoreMode: Binding.RestoreBindingOrValue
  }
  Binding {
    target: root.hostWindow
    property: "margins.right"
    value: root.edge === "right" ? -root.parkDistance : 0
    when: root.active
    restoreMode: Binding.RestoreBindingOrValue
  }
}
