import QtQuick
import Quickshell
import Quickshell.Io

// GPU stat widget — purple text, bar urgent color on critical (≥85 °C).
Item {
  id: root

  property var bar
  property string moduleName
  property var settings

  implicitWidth: label.implicitWidth + 15
  implicitHeight: bar ? bar.barSize : 26

  property string outputText: ""
  property bool   outputActive: false
  property string tooltipText: ""
  // The bar shows a tooltip only while its target reports hover.
  readonly property bool tooltipHovered: mouse.containsMouse

  // Normal colour follows the Omarchy theme, as cava does: bright_magenta from the
  // current theme's colors.toml, live on theme change. The fallback is
  // Tokyo Night's bright_magenta, used until the file is read or if a theme lacks it.
  readonly property string themeKey: "bright_magenta"
  property color normalColor: "#bb9af7"

  FileView {
    path: (Quickshell.env("XDG_STATE_HOME") || Quickshell.env("HOME") + "/.local/state") + "/omarchy/current/theme/colors.toml"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      var match = String(text()).match(new RegExp("^" + root.themeKey + "\\s*=\\s*\"#([0-9a-fA-F]{6})\"", "m"))
      root.normalColor = match ? "#" + match[1] : "#bb9af7"
    }
  }
  readonly property color activeColor: bar ? bar.urgent : "#ef4444"

  function update(raw) {
    var data
    try { data = JSON.parse(raw) } catch(e) { data = {} }
    outputText   = data.text || String(raw || "").trim()
    var tip      = String(data.tooltip || "")
    if (tip !== tooltipText) {
      tooltipText = tip
      if (tooltipHovered && bar) bar.showTooltip(root, tooltipText)
    }
    var klass    = data.class || data.alt || ""
    outputActive = klass === "active" ||
                   (Array.isArray(klass) && klass.indexOf("active") !== -1)
  }

  function runProcess() {
    if (!proc.running) proc.running = true
  }

  Text {
    id: label
    anchors.centerIn: parent
    text: root.outputText
    color: root.outputActive ? root.activeColor : root.normalColor
    font.family: root.bar ? root.bar.fontFamily : ""
    font.pixelSize: 12
    renderType: Text.NativeRendering
    Behavior on color { ColorAnimation { duration: 160 } }
  }

  MouseArea {
    id: mouse
    anchors.fill: parent
    hoverEnabled: true
    onEntered: if (root.bar) root.bar.showTooltip(root, root.tooltipText)
    onExited: if (root.bar) root.bar.hideTooltip(root)
    cursorShape: Qt.PointingHandCursor
    onClicked: if (root.bar) root.bar.run("missioncenter")
  }

  Process {
    id: proc
    command: [Quickshell.env("HOME") + "/.config/omarchy/bar/scripts/system-stat", "gpu"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.update(text)
    }
  }

  Timer {
    interval: 3000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.runProcess()
  }
}
