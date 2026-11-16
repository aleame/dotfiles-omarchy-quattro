import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import qs.Commons
import qs.Ui

BarWidget {
  id: root
  moduleName: "omarchy.workspaces"

  // Every monitor has workspaces 1-10 of its own, which Hyprland numbers in a
  // block of ten per monitor: 1-10, 11-20, and so on (see
  // default/hypr/monitor-workspaces.lua). Each bar shows its own monitor's block,
  // numbered 1-10, and the one that monitor shows, whichever monitor has focus.
  readonly property int slots: 10

  readonly property var monitor: {
    var window = root.QsWindow.window
    var screen = window ? window.screen : null
    return screen ? Hyprland.monitorFor(screen) : Hyprland.focusedMonitor
  }
  readonly property string monitorName: root.monitor ? root.monitor.name : ""

  // Connector -> block, from the file Hyprland keeps them in.
  property var blocks: ({})

  function readBlocks(text) {
    var next = {}
    var lines = String(text || "").split("\n")
    for (var i = 0; i < lines.length; i++) {
      var fields = lines[i].split("\t")
      if (fields.length >= 3 && fields[1] !== "") next[fields[1]] = parseInt(fields[0], 10)
    }
    root.blocks = next
  }

  FileView {
    path: (Quickshell.env("XDG_STATE_HOME") || Quickshell.env("HOME") + "/.local/state") + "/omarchy/monitor-workspaces"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.readBlocks(text())
    onLoadFailed: root.readBlocks("")
  }

  function blockOf(id) {
    return Math.floor((id - 1) / root.slots)
  }

  function slotOf(id) {
    return (id - 1) % root.slots + 1
  }

  function activeWorkspaceId() {
    return root.monitor && root.monitor.activeWorkspace ? root.monitor.activeWorkspace.id : -1
  }

  // Until Hyprland has written the file, the workspace a monitor shows is in
  // its own block.
  readonly property int block: {
    var block = root.blocks[root.monitorName]
    if (block !== undefined) return block
    var active = root.activeWorkspaceId()
    return active > 0 ? root.blockOf(active) : 0
  }

  function workspaceById(id) {
    var values = Hyprland.workspaces.values
    for (var i = 0; i < values.length; i++) {
      if (values[i].id === id) return values[i]
    }

    return null
  }

  // The first five of the monitor's own, and any of the rest that exist. After
  // them come workspaces that are only visiting: those of a monitor that is
  // unplugged, which had no room to join this one's.
  //
  // Personal layout: DP-1 always lists 1-9 and a button for workspace 0, which
  // lives on DP-3. DP-3 lists only workspace 0. Either still lists anything else
  // that exists in its block. Must match ~/.config/hypr/bindings.lua.
  readonly property string mainMonitor: "DP-1"
  readonly property string zeroMonitor: "DP-3"
  readonly property int zeroId: 20 // shown as workspace 0; tenth slot of DP-3's block

  function workspaceIds() {
    var base = root.block * root.slots
    var ids = [base + 1, base + 2, base + 3, base + 4, base + 5]
    if (root.monitorName === root.mainMonitor) ids = [1, 2, 3, 4, 5, 6, 7, 8, 9]
    else if (root.monitorName === root.zeroMonitor) ids = [root.zeroId]
    var guests = []
    var values = Hyprland.workspaces.values

    for (var i = 0; i < values.length; i++) {
      var id = values[i].id
      if (id <= 0) continue
      if (root.blockOf(id) === root.block) {
        if (ids.indexOf(id) === -1) ids.push(id)
      } else if (values[i].monitor && values[i].monitor.name === root.monitorName) {
        guests.push(id)
      }
    }

    ids.sort(function(left, right) { return left - right })
    guests.sort(function(left, right) { return left - right })
    if (root.monitorName === root.mainMonitor) ids.push(root.zeroId)
    return ids.concat(guests)
  }

  function dispatch(expression) {
    if (root.bar) root.bar.run("hyprctl dispatch " + Util.shellQuote(expression))
  }

  function focusWorkspace(id) {
    if (id === root.zeroId) {
      root.dispatch("o.workspaces.focus(" + root.slots + ", \"" + root.zeroMonitor + "\")")
    } else if (root.blockOf(id) === root.block) {
      root.dispatch("o.workspaces.focus(" + root.slotOf(id) + ", \"" + root.monitorName + "\")")
    } else {
      root.dispatch("hl.dsp.focus({ workspace = \"" + id + "\" })")
    }
  }

  // A wheel notch moves one entry along the row, and a touchpad adds up its
  // smaller deltas until they make a notch's worth.
  property real wheelAccumulator: 0

  function scrollWorkspaces(delta) {
    var wheel = Util.wheelSteps(root.wheelAccumulator, delta)
    root.wheelAccumulator = wheel.remainder
    if (wheel.steps === 0) return

    // The same loop as SUPER+LEFT/RIGHT, defined in ~/.config/hypr/bindings.lua:
    // 1-9 on DP-1, then workspace 0 on DP-3, then back to 1. Up is previous.
    root.dispatch("o.step_workspace(" + (-wheel.steps) + ")")
  }

  // The workspace each monitor shows carries its layout: a square tiles, a
  // circle scrolls, and a triangle floats. Super + L cycles to the next one;
  // clicking it does nothing.
  property string activeMode: "dwindle"
  property bool modeStale: false

  function modeGlyph(mode) {
    if (mode === "scrolling") return "󰝥"
    if (mode === "floating") return "󰔶"
    return "󱓻"
  }

  // A layout only changes through the layout commands, which ask for a refresh,
  // or a config reload, so each workspace's mode is read once and cached rather
  // than running the script on every workspace switch.
  property var modeCache: ({})
  property int modeGeneration: 0
  property int modeProcWorkspace: -1
  property int modeProcGeneration: 0

  function showActiveMode() {
    var mode = root.modeCache[root.activeWorkspaceId()]
    if (mode !== undefined) root.activeMode = mode
    else readMode()
  }

  function readMode() {
    if (modeProc.running) {
      root.modeStale = true
      return
    }
    var id = root.activeWorkspaceId()
    if (id === -1) return
    root.modeProcWorkspace = id
    root.modeProcGeneration = root.modeGeneration
    modeProc.command = ["omarchy-hyprland-workspace-layout-current", String(id)]
    modeProc.running = true
  }

  function refresh() {
    root.modeCache = ({})
    root.modeGeneration++
    readMode()
  }

  Component.onCompleted: refresh()
  onMonitorChanged: root.showActiveMode()

  Connections {
    target: root.monitor
    function onActiveWorkspaceChanged() { root.showActiveMode() }
  }

  Connections {
    target: Hyprland
    function onRawEvent(event) {
      var name = event ? String(event.name) : ""
      if (name === "configreloaded") root.refresh()
      // Quickshell credits every workspace switch to the focused monitor, as
      // the event doesn't say which one switched, and misses the workspace a
      // monitor falls back to when its own is moved away. Moving workspaces
      // between monitors switches the others, so ask Hyprland for the truth.
      // A workspace that changes number is only learned by asking too. Every
      // bar shares what Hyprland answers, so one asks after a plain switch.
      var switched = name === "workspacev2" && root.monitor !== null && root.monitor.focused
      if (switched || name === "moveworkspacev2" || name === "changeworkspaceid") {
        Hyprland.refreshMonitors()
        Hyprland.refreshWorkspaces()
      }
    }
  }

  Process {
    id: modeProc
    stdout: StdioCollector {
      onStreamFinished: {
        var mode = text.trim()
        // A read that started before a refresh may predate the change.
        if (!mode || root.modeProcGeneration !== root.modeGeneration) return
        root.modeCache[root.modeProcWorkspace] = mode
        if (root.modeProcWorkspace === root.activeWorkspaceId()) root.activeMode = mode
      }
    }
    onExited: {
      if (!root.modeStale) return
      root.modeStale = false
      // Deferred: the process still reports running while it signals exit.
      Qt.callLater(root.showActiveMode)
    }
  }

  // Super + L and the default layout change the mode without a focus change,
  // so they ask every bar to read it again.
  ShellIpc {
    target: "omarchy.workspaces"

    function refresh(): void { root.broadcast("refresh") }
  }

  // ---- App icons (personal addition, idea from tornikegomareli.spaces)
  //
  // Beside each workspace number: one icon per app open on it, up to
  // maxIcons, then "+N". Icons come from the apps' desktop entries.
  readonly property int maxIcons: 3
  readonly property int iconSize: 17
  readonly property real numberSize: 14
  // Background of the active workspace: white at this opacity.
  readonly property color activeFill: Qt.rgba(1, 1, 1, 0.22)
  property var iconCache: ({})

  function appIdOf(toplevel) {
    if (toplevel.wayland && toplevel.wayland.appId) return String(toplevel.wayland.appId)
    var ipc = toplevel.lastIpcObject
    return ipc && ipc["class"] ? String(ipc["class"]) : ""
  }

  // ---- Terminal apps: a terminal shows the icon of the app running in it.
  //
  // Every 2 s `ps` gives the process tree; under each terminal window the
  // first known program below the shell wins (zsh -> claude, zsh -> nvim).
  // Node scripts show as "node .../bin/copilot", so for an interpreter the
  // script's name counts. Add an app with a line here: its id, the program
  // names it runs as, and an icon (theme icon name, file path, or asset).
  // An app without an icon shows its first letter.
  // claude/codex/grok logos and the Claude title pattern come from
  // tornikegomareli.spaces (MIT); copilot/ollama/qwen from Simple Icons
  // 16.37.0 (CC0), coloured for the dark bar.
  readonly property var cliApps: [
    { id: "claude",   names: ["claude"],              icon: Qt.resolvedUrl("assets/claude.svg") },
    { id: "codex",    names: ["codex"],               icon: Qt.resolvedUrl("assets/codex.svg") },
    { id: "grok",     names: ["grok"],                icon: Qt.resolvedUrl("assets/grok.svg") },
    { id: "opencode", names: ["opencode"],            icon: "ai.opencode" },
    { id: "agy",      names: ["agy", "antigravity"],  icon: "/usr/share/pixmaps/antigravity-ide.png" },
    { id: "nvim",     names: ["nvim", "vim", "vi"],   icon: "nvim" },
    { id: "helix",    names: ["helix", "hx"],         icon: "helix" },
    { id: "copilot",  names: ["copilot"],             icon: Qt.resolvedUrl("assets/copilot.svg") },
    { id: "qwen",     names: ["qwen"],                icon: Qt.resolvedUrl("assets/qwen.svg") },
    { id: "ollama",   names: ["ollama"],              icon: Qt.resolvedUrl("assets/ollama.svg") }
  ]
  readonly property var interpreters: ["node", "nodejs", "bun", "deno", "python", "python3"]
  readonly property var terminalIds: ["alacritty", "org.alacritty.alacritty", "kitty", "foot", "footclient",
    "ghostty", "com.mitchellh.ghostty", "wezterm", "org.wezfurlong.wezterm", "xterm"]
  // Claude Code's title mark (✳ idle, ◐◓◑◒ / · working), used until ps answers.
  readonly property var claudeTitle: /^[✳✢✶✻✽·◐-◓⏺] |\bClaude Code\b/
  readonly property string claudeId: "cli.claude"

  // { terminal window pid: cli app id }, from the last ps run.
  property var terminalApps: ({})

  function baseName(word) {
    var s = String(word || "")
    return s.slice(s.lastIndexOf("/") + 1)
  }

  // The cli app a process command line belongs to, or "".
  function cliAppOf(args) {
    var words = String(args || "").trim().split(/\s+/)
    var name = root.baseName(words[0])
    if (root.interpreters.indexOf(name) !== -1)
      name = root.baseName(words[1])
    else if (name === "gh" && words[1] === "copilot")
      name = "copilot"
    for (var i = 0; i < root.cliApps.length; i++)
      if (root.cliApps[i].names.indexOf(name) !== -1) return root.cliApps[i].id
    return ""
  }

  function readProcesses(text) {
    var children = ({})
    var argsOf = ({})
    var lines = String(text || "").split("\n")
    for (var i = 0; i < lines.length; i++) {
      var m = lines[i].match(/^\s*(\d+)\s+(\d+)\s+(.*)$/)
      if (!m) continue
      argsOf[m[1]] = m[3]
      if (!children[m[2]]) children[m[2]] = []
      children[m[2]].push(m[1])
    }
    var next = ({})
    var toplevels = Hyprland.toplevels.values
    for (var t = 0; t < toplevels.length; t++) {
      if (root.terminalIds.indexOf(root.appIdOf(toplevels[t]).toLowerCase()) === -1) continue
      var pid = String(root.windowPid(toplevels[t]))
      // Breadth-first below the terminal, so the app nearest the shell wins
      // over anything it starts itself (Claude's tool commands, LSP servers).
      var queue = (children[pid] || []).slice()
      for (var q = 0; q < queue.length && q < 400; q++) {
        var app = root.cliAppOf(argsOf[queue[q]])
        if (app) { next[pid] = app; break }
        var kids = children[queue[q]] || []
        for (var k = 0; k < kids.length; k++) queue.push(kids[k])
      }
    }
    if (JSON.stringify(next) !== JSON.stringify(root.terminalApps)) root.terminalApps = next
  }

  Process {
    id: psProc
    command: ["ps", "-eo", "pid=,ppid=,args="]
    stdout: StdioCollector { onStreamFinished: root.readProcesses(text) }
  }

  Timer {
    interval: 2000
    repeat: true
    running: true
    triggeredOnStart: true
    onTriggered: if (!psProc.running) psProc.running = true
  }

  function shownAppIdOf(toplevel) {
    var id = root.appIdOf(toplevel)
    if (root.terminalIds.indexOf(id.toLowerCase()) === -1) return id
    var app = root.terminalApps[String(root.windowPid(toplevel))]
    if (app) return "cli." + app
    if (root.claudeTitle.test(String(toplevel.title || ""))) return root.claudeId
    return id
  }

  // Distinct app ids on a workspace, in window order.
  function appsOn(workspace) {
    if (!workspace) return []
    var out = []
    var toplevels = workspace.toplevels.values
    for (var i = 0; i < toplevels.length; i++) {
      var id = root.shownAppIdOf(toplevels[i])
      if (id !== "" && out.indexOf(id) === -1) out.push(id)
    }
    return out
  }

  function iconFor(appId) {
    if (appId.indexOf("cli.") === 0) {
      for (var c = 0; c < root.cliApps.length; c++) {
        if ("cli." + root.cliApps[c].id !== appId) continue
        var icon = String(root.cliApps[c].icon || "")
        if (icon === "") return ""
        if (icon.indexOf("file://") === 0 || icon.indexOf("qrc:") === 0) return icon
        return icon.charAt(0) === "/" ? "file://" + icon : Quickshell.iconPath(icon, true)
      }
      return ""
    }
    var cached = root.iconCache[appId]
    if (cached !== undefined) return cached
    var entry = DesktopEntries.byId(appId) || DesktopEntries.byId(appId.toLowerCase())
    var dot = appId.lastIndexOf(".")
    if (!entry && dot > 0) entry = DesktopEntries.byId(appId.slice(dot + 1).toLowerCase())
    if (!entry) entry = DesktopEntries.heuristicLookup(appId)
    var name = entry && entry.icon ? String(entry.icon) : appId
    var source = name.charAt(0) === "/" ? "file://" + name : Quickshell.iconPath(name, true)
    if (source === "" && name !== appId.toLowerCase()) source = Quickshell.iconPath(appId.toLowerCase(), true)
    root.iconCache[appId] = source
    return source
  }

  // Newly installed apps can bring icons that were missing before.
  Connections {
    target: DesktopEntries
    function onApplicationsChanged() { root.iconCache = ({}) }
  }

  // Window open, close, move and title events, so the icons follow the
  // windows (the title is what tells a Claude Code terminal apart).
  Connections {
    target: Hyprland
    function onRawEvent(event) {
      var name = event ? String(event.name) : ""
      if (name === "openwindow" || name === "closewindow" || name === "movewindowv2" || name === "windowtitlev2")
        Hyprland.refreshToplevels()
    }
  }

  // ---- Claude Code status badges (personal addition, after tornikegomareli.spaces)
  //
  // hooks/claude-hook, run by Claude Code's hooks, reports each session here:
  //   omarchy-shell alex.workspaces agent <session> <working|waiting|done|end> <pids>
  // pids is Claude's process and its ancestors; the terminal window whose pid
  // is among them gets the badge on its icon. "done" clears once that window
  // is focused, and a session whose Claude process is gone is dropped.
  property var agents: ({}) // { session: { state, pids: [int] } }

  function parsePids(csv) {
    var out = []
    var parts = String(csv || "").split(",")
    for (var i = 0; i < parts.length && out.length < 64; i++) {
      var pid = parseInt(parts[i], 10)
      if (pid > 1) out.push(pid)
    }
    return out
  }

  function windowPid(toplevel) {
    var ipc = toplevel ? toplevel.lastIpcObject : null
    return ipc && ipc.pid ? ipc.pid : 0
  }

  function agentOwns(agent, toplevel) {
    var pid = root.windowPid(toplevel)
    return pid > 0 && agent.pids.indexOf(pid) !== -1
  }

  function applyAgent(session, state, pidsCsv) {
    var next = ({})
    for (var k in root.agents) if (k !== session) next[k] = root.agents[k]
    if (state !== "end") {
      if (["working", "waiting", "done"].indexOf(state) === -1) return
      var agent = { state: state, pids: root.parsePids(pidsCsv) }
      if (agent.pids.length === 0) return
      // Finishing in the window you are looking at needs no check mark.
      if (state === "done" && root.agentOwns(agent, Hyprland.activeToplevel)) agent.state = "idle"
      next[session] = agent
    }
    root.agents = next
  }

  // The badge for one icon: the most urgent state among the windows behind it.
  function badgeFor(workspace, appId) {
    var agents = root.agents
    if (!workspace) return ""
    var rank = { waiting: 3, working: 2, done: 1 }
    var best = ""
    var toplevels = workspace.toplevels.values
    for (var i = 0; i < toplevels.length; i++) {
      if (root.shownAppIdOf(toplevels[i]) !== appId) continue
      for (var k in agents) {
        var state = agents[k].state
        if (rank[state] && root.agentOwns(agents[k], toplevels[i]) && (!best || rank[state] > rank[best])) best = state
      }
    }
    return best
  }

  // Looking at a finished session's window clears its check mark.
  Connections {
    target: Hyprland
    function onActiveToplevelChanged() {
      var active = Hyprland.activeToplevel
      var changed = false
      var next = ({})
      for (var k in root.agents) {
        var agent = root.agents[k]
        if (agent.state === "done" && root.agentOwns(agent, active)) {
          agent = { state: "idle", pids: agent.pids }
          changed = true
        }
        next[k] = agent
      }
      if (changed) root.agents = next
    }
  }

  // One IPC handler serves every monitor's bar, so hand the report to all of them.
  IpcHandler {
    target: "alex.workspaces"

    function agent(session: string, state: string, pids: string): void {
      var items = root.bar && typeof root.bar.moduleWidgets === "function" ? root.bar.moduleWidgets(root.bar.moduleName) : []
      if (items.indexOf(root) === -1) items = items.concat([root])
      for (var i = 0; i < items.length; i++)
        if (items[i] && typeof items[i].applyAgent === "function") items[i].applyAgent(String(session), String(state), String(pids))
    }
  }

  // A Claude that crashed never says "end": every 30 s, drop sessions whose
  // Claude process (the first pid) is gone. The probe prints a marker first,
  // so a probe that failed to run never wipes the badges.
  property var probeAlive: []
  property bool probeOk: false

  Process {
    id: agentProbe
    stdout: SplitParser {
      onRead: function(line) {
        var text = String(line).trim()
        if (text === "probe") root.probeOk = true
        else if (parseInt(text, 10) > 1) root.probeAlive.push(parseInt(text, 10))
      }
    }
    onExited: {
      if (!root.probeOk) return
      var next = ({})
      for (var k in root.agents)
        if (root.probeAlive.indexOf(root.agents[k].pids[0]) !== -1) next[k] = root.agents[k]
      root.agents = next
    }
  }

  Timer {
    interval: 30000
    repeat: true
    running: Object.keys(root.agents).length > 0
    onTriggered: {
      if (agentProbe.running) return
      var pids = []
      for (var k in root.agents) pids.push(root.agents[k].pids[0])
      root.probeAlive = []
      root.probeOk = false
      // Only integers from parsePids reach the command line.
      agentProbe.command = ["bash", "-c", "echo probe; for p in " + pids.join(" ") + "; do [[ -d /proc/$p ]] && echo $p; done"]
      agentProbe.running = true
    }
  }

  readonly property real trailingGap: root.vertical ? 0 : Style.spaceReal(1.5)

  implicitWidth: grid.implicitWidth + trailingGap
  implicitHeight: grid.implicitHeight

  GridLayout {
    id: grid
    anchors.fill: parent
    anchors.rightMargin: root.trailingGap
    columns: root.vertical ? 1 : root.workspaceIds().length
    columnSpacing: root.vertical ? 0 : Style.space(1)
    rowSpacing: root.vertical ? Style.space(2) : 0

    Repeater {
      model: root.workspaceIds()

      // The number button, unchanged, with the workspace's app icons after it.
      Row {
        id: entry
        required property int modelData
        required property int index

        readonly property var workspace: root.workspaceById(modelData)
        readonly property bool occupied: workspace !== null && workspace.toplevels.values.length > 0
        readonly property bool shown: root.monitor !== null && root.monitor.activeWorkspace !== null && root.monitor.activeWorkspace.id === modelData
        readonly property int slot: root.slotOf(modelData)
        readonly property bool firstGuest: modelData !== root.zeroId && root.blockOf(modelData) !== root.block && index > 0 && root.blockOf(root.workspaceIds()[index - 1]) === root.block
        readonly property var apps: root.vertical ? [] : root.appsOn(workspace)

        // A gap sets visiting workspaces apart from the monitor's own.
        Layout.leftMargin: firstGuest && !root.vertical ? Style.space(6) : 0
        Layout.topMargin: firstGuest && root.vertical ? Style.space(6) : 0

        spacing: 0
        opacity: occupied || shown ? 1 : 0.5

        WidgetButton {
          bar: root.bar
          text: entry.shown ? root.modeGlyph(root.activeMode) : (entry.modelData === root.zeroId ? "0" : String(entry.slot))
          fontSize: root.numberSize
          horizontalMargin: 6
          verticalPadding: 6
          fixedWidth: root.vertical ? root.barSize : Style.space(20)
          fixedHeight: root.barSize
          onPressed: function() {
            if (!entry.shown) root.focusWorkspace(entry.modelData)
          }
          onWheelMoved: function(delta) { root.scrollWorkspaces(delta) }

          // Light square box behind the active workspace (number + its icons).
          // Lives inside the button so the Row doesn't lay it out; z -1
          // keeps it under the glyph, and the icons draw after it.
          Rectangle {
            z: -1
            x: 1
            width: entry.width - 2
            height: parent.height
            anchors.verticalCenter: parent.verticalCenter
            radius: 3
            color: root.activeFill
            opacity: entry.shown ? 1 : 0
            Behavior on opacity { NumberAnimation { duration: Style.duration(160) } }
          }
        }

        Item {
          visible: entry.apps.length > 0
          width: visible ? icons.implicitWidth + 4 : 0
          height: root.barSize

          Row {
            id: icons
            anchors.verticalCenter: parent.verticalCenter
            spacing: 3

            Repeater {
              model: entry.apps.slice(0, root.maxIcons)

              Image {
                required property string modelData
                anchors.verticalCenter: parent.verticalCenter
                width: root.iconSize
                height: root.iconSize
                // Decoded at 3x so it stays sharp at fractional scales (1.6 here).
                sourceSize.width: root.iconSize * 3
                sourceSize.height: root.iconSize * 3
                fillMode: Image.PreserveAspectFit
                smooth: true
                mipmap: true
                asynchronous: true
                source: root.iconFor(modelData)
                // An app without an icon gets its first letter instead.
                Text {
                  anchors.centerIn: parent
                  visible: parent.status !== Image.Ready
                  textFormat: Text.PlainText
                  text: parent.modelData.split(".").pop().charAt(0).toUpperCase()
                  color: root.bar ? root.bar.foreground : "white"
                  font.family: root.bar ? root.bar.fontFamily : ""
                  font.pixelSize: 11
                }

                // Claude Code status: pulsing dot while working, red "!" when
                // it waits for you, check mark when done.
                Rectangle {
                  id: badge
                  readonly property string kind: root.badgeFor(entry.workspace, parent.modelData)
                  readonly property bool pulsing: kind === "working" && Style.duration(700) > 0
                  visible: kind !== ""
                  width: 9
                  height: 9
                  radius: 4.5
                  anchors.right: parent.right
                  anchors.bottom: parent.bottom
                  anchors.rightMargin: -3
                  anchors.bottomMargin: -2
                  color: kind === "waiting" ? (root.bar ? root.bar.urgent : "#f7768e") : Color.accent
                  border.width: 1
                  border.color: root.bar ? root.bar.background : "black"
                  opacity: 1
                  onPulsingChanged: if (!pulsing) opacity = 1

                  SequentialAnimation on opacity {
                    running: badge.pulsing
                    loops: Animation.Infinite
                    NumberAnimation { to: 0.35; duration: Style.duration(700); easing.type: Easing.InOutSine }
                    NumberAnimation { to: 1; duration: Style.duration(700); easing.type: Easing.InOutSine }
                  }

                  Text {
                    anchors.centerIn: parent
                    visible: badge.kind === "waiting" || badge.kind === "done"
                    textFormat: Text.PlainText
                    text: badge.kind === "waiting" ? "!" : "✓"
                    color: root.bar ? root.bar.background : "black"
                    font.pixelSize: 7
                    font.bold: true
                  }
                }
              }
            }

            Text {
              visible: entry.apps.length > root.maxIcons
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: "+" + (entry.apps.length - root.maxIcons)
              color: root.bar ? root.bar.foreground : "white"
              font.family: root.bar ? root.bar.fontFamily : ""
              font.pixelSize: 10
            }
          }

          // The icons act like the number: click to go there, scroll to step.
          MouseArea {
            anchors.fill: parent
            cursorShape: entry.shown ? Qt.ArrowCursor : Qt.PointingHandCursor
            onClicked: if (!entry.shown) root.focusWorkspace(entry.modelData)
            onWheel: function(wheel) { root.scrollWorkspaces(wheel.angleDelta.y) }
          }
        }
      }
    }
  }
}
