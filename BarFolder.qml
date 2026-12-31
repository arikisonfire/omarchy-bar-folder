import QtQuick
import Quickshell
import Quickshell.Io
import qs.Ui
import qs.Commons
import qs.Commons as Commons
import "lib/FolderModel.js" as FolderModel

// Bar Folder: a simple folder for bar icons. One icon on the bar; its panel
// shows a tile per widget inside. Clicking a tile opens that widget's own
// popup (it takes over from this panel), right/middle click and scroll are
// forwarded to the widget.
//
// Drag and drop: drop a bar icon onto the folder icon to move it in; drag a
// tile out of the panel (onto the bar, or anywhere outside the panel) to put
// it back on the bar; drop a tile on another tile to reorder. Pull the folder
// icon itself off the bar, and the widgets inside take its place there.
//
// shell.json entry:
//   { "id": "io.github.arikisonfire.bar-folder",
//     "widgets": ["omarchy.bluetooth", ...],      // order = tile order; a further
//                                                 // instance of a widget is {"id": ..., ...}
//     "labels": { "<id>": "Tile title" },         // optional
//     "icons": { "<id>": "<glyph>" },             // optional, used when the widget draws no glyph
//     "columns": 2,                                // optional
//     "widgetSettings": { "<id>": { ... } } }     // inline settings for each widget inside
//
// A widget inside saves its settings through layout.sh `settings`, under the
// same lock as every layout change and as a change of its own tile in the
// current shell.json (see "settings of the widgets inside" below).
//
// Until "widgets" exists the panel offers to move the default set in; the
// bar layout is only ever changed after that confirmation or a drag.
Panel {
  id: root
  moduleName: "io.github.arikisonfire.bar-folder"
  ipcTarget: "io.github.arikisonfire.bar-folder"
  manageIpc: false

  readonly property var defaultWidgets: [
    "omarchy.bluetooth", "omarchy.network", "omarchy.audio", "omarchy.monitor", "builtin.notifications"
  ]
  readonly property var defaultLabels: ({
    "omarchy.bluetooth": "Bluetooth",
    "omarchy.network": "Wi-Fi",
    "omarchy.audio": "Sound",
    "omarchy.monitor": "Display",
    "builtin.notifications": "Notifications"
  })

  readonly property bool configured: root.settings !== null && root.settings !== undefined
    && root.settings.widgets !== undefined && root.settings.widgets !== null
  // Every entry of `widgets`, in order, under a key it keeps while it moves
  // about the folder or its settings change (lib/FolderModel.js). A plain id
  // keeps its inline bar settings in widgetSettings[id] (as before 1.2.0); a
  // widget that came in again (one tray widget per tray app, say) is an
  // object like a bar entry, {id, ...settings}. The widget behind a tile
  // reads and saves its settings under the tile's key, never by position, so
  // it keeps to its own entry however the list changes under it.
  property var keyMemo: ({})
  readonly property var folderItems: FolderModel.folderItems(root.setting("widgets", []), root.keyMemo)
  // The tiles' keys and ids, in order: it changes when tiles come, go or
  // move, not when a widget's settings change.
  readonly property string tileShape: JSON.stringify(root.folderItems.map(function(item) { return { key: item.key, id: item.id } }))
  // The ids to resolve, each once and sorted, so a reorder leaves it as is.
  readonly property string idSet: FolderModel.idSet(root.folderItems)

  // The inline bar settings of the tile under `key`: what its widget saved
  // last while shell.json does not show that yet, else what shell.json holds.
  // null once the tile has left.
  function settingsFor(key) {
    var stored = FolderModel.settingsFor(root.folderItems, root.widgetSettings, key)
    var saved = FolderModel.savedSettings(root.saves, key)
    return stored !== null && saved !== undefined ? saved : stored
  }
  readonly property var labels: root.setting("labels", ({}))
  readonly property var icons: root.setting("icons", ({}))
  readonly property var widgetSettings: root.setting("widgetSettings", ({}))
  readonly property int columns: Math.max(1, Math.min(4, Math.round(Number(root.setting("columns", 2)) || 2)))

  // What resolve-widgets.sh found for each id, from the last run that ended
  // well while its ids were still the folder's (resolutionSet).
  property var resolution: ({})
  property string resolutionSet: ""
  property string resolvingSet: ""
  // Asked for again while a run was busy, whose answer may be out of date.
  property bool resolveAgain: false
  // Runs that failed, in a row.
  property int resolveFailures: 0
  // The tiles in order, each under its key, with its id's record.
  readonly property var tiles: FolderModel.tiles(JSON.parse(root.tileShape), root.resolution)
  readonly property var tileKeys: root.tiles.map(function(tile) { return tile.key })
  // What each hosted widget is built from, in a fixed order (hosts below).
  readonly property var hostSpecs: FolderModel.hostSpecs(root.tiles)
  // Our own service (FolderService.qml), which runs the services of the
  // plugins inside the folder. The shell creates it once for all bars.
  readonly property var folderService: root.bar && root.bar.shell
    && typeof root.bar.shell.serviceFor === "function" ? root.bar.shell.serviceFor(root.moduleName) : null
  // The bar's configuration, for the plugins inside.
  readonly property string barConfigJson: FolderModel.barConfigJson(
    root.bar && root.bar.shell ? root.bar.shell.barConfig : null, root.bar ? root.bar.layoutConfig : null)
  property int selectedIndex: 0
  property bool cursorActive: false

  readonly property int tileWidth: Style.space(158)
  readonly property int tileHeight: Style.space(58)
  readonly property int tileGap: Style.space(8)

  // Hosted widgets are found by their tile's key. hostsRevision counts the
  // hosts coming and going, for bindings that look one up.
  property int hostsRevision: 0

  function hostByKey(key) {
    for (var i = 0; i < hosts.count; i++) {
      var host = hosts.itemAt(i)
      if (host && host.widgetKey === key) return host
    }
    return null
  }

  function tileFor(key) {
    var list = root.tiles
    for (var i = 0; i < list.length; i++) if (list[i].key === key) return list[i]
    return null
  }

  function tilePosition(key) {
    var list = root.tiles
    for (var i = 0; i < list.length; i++) if (list[i].key === key) return i
    return -1
  }

  // The widget of the first tile, in folder order, with this widget or
  // plugin id.
  function hostFor(id) {
    var list = root.tiles
    for (var i = 0; i < list.length; i++) if (list[i].id === id) return root.hostByKey(list[i].key)
    for (var j = 0; j < list.length; j++) if (list[j].pluginId === id) return root.hostByKey(list[j].key)
    return null
  }

  // Every hosted widget with this widget id, in folder order.
  function hostsFor(id) {
    var found = []
    root.tiles.forEach(function(tile) {
      var host = tile.id === id ? root.hostByKey(tile.key) : null
      if (host) found.push(host)
    })
    return found
  }

  // FolderService hears of the tiles once they are known. A folder that was
  // just built (a monitor was plugged in, say) does not know them yet, and an
  // empty list would stop every service of the plugins inside.
  function syncServices() {
    if (root.resolutionSet !== root.idSet) return
    if (root.folderService && typeof root.folderService.sync === "function")
      root.folderService.sync(root.tiles)
  }

  // FolderService passes the calls of the services it runs on to a folder:
  // `summon`, `hide` or `toggle` for the plugin's own widget, and settings to
  // save.
  property var attachedService: null

  function attachService(service) {
    var old = root.attachedService
    if (service === old) return
    root.attachedService = service
    if (old && typeof old.detach === "function") old.detach(root)
    if (service && typeof service.attach === "function") service.attach(root)
  }

  function callHosted(pluginId, method) {
    var host = root.hostFor(pluginId)
    return !!host && host.callOwn(method)
  }

  function hostedOpen(pluginId) {
    var host = root.hostFor(pluginId)
    return !!host && root.hostsFor(host.widgetId).some(function(copy) { return copy.opened })
  }

  function saveHosted(pluginId, values) {
    var host = root.hostFor(pluginId)
    if (!host) return false
    root.persistWidgetSettings(host.widgetKey, values)
    return true
  }

  // A call from outside, a hotkey say, reaches one folder, whichever monitor
  // the user is on. These find the folder, or the widget in it, that it means
  // (FolderService.folderFor).
  function screenName() {
    var window = button.QsWindow.window
    return window && window.screen ? String(window.screen.name || "") : ""
  }

  function folderFor(shows) {
    var service = root.attachedService
    return (service && typeof service.folderFor === "function" ? service.folderFor(shows) : null) || root
  }

  function meantFolder() {
    return root.folderFor(function(folder) { return folder.opened })
  }

  function meantHost(id) {
    return root.folderFor(function(folder) { return folder.hostedOpen(id) }).hostFor(id)
  }

  // The first line of a widget's tooltip, without a leading "<title> · ".
  // Tooltips are often several lines, which would overflow the tile.
  function statusLine(text, title) {
    var lines = String(text || "").split("\n")
    var line = ""
    for (var i = 0; i < lines.length && !line; i++) line = lines[i].trim()
    var prefix = String(title || "") + " · "
    if (title && line.indexOf(prefix) === 0 && line.length > prefix.length) line = line.slice(prefix.length)
    // A status that only repeats the title says nothing.
    if (title && line === String(title)) return ""
    return line
  }

  // ---- looking the widgets up ------------------------------------------------
  // The ids go to the resolver each once and sorted, and the tiles take
  // their records by id, so a reorder needs no run. A run that ends after
  // the ids changed is dropped and the new ids are resolved
  // (finishResolve). With `again` it also runs for ids it has an answer for:
  // the answer depends on shell.json too, on the plugins that are disabled,
  // stand in for a built-in or are run by the shell itself.
  function resolveWidgets(again) {
    if (resolver.running) {
      if (again === true) root.resolveAgain = true
      return
    }
    var set = root.idSet
    if (set === root.resolutionSet && again !== true) return
    resolveRetry.stop()
    if (set === "[]") {
      root.resolveFailures = 0
      root.takeResolution(({}))
      root.resolutionSet = set
      return
    }
    root.resolvingSet = set
    var script = String(Qt.resolvedUrl("resolve-widgets.sh")).replace(/^file:\/\//, "")
    // The folder's widget ids travel in the environment, never as
    // arguments: other local accounts can read a process's arguments in
    // /proc, not its environment.
    resolver.result = -1
    resolver.command = [script]
    resolver.environment = { BAR_FOLDER_WIDGETS: set }
    resolver.running = true
    resolveWatchdog.restart()
  }

  // The same answer once more changes nothing, so no tile is built anew.
  function takeResolution(found) {
    if (JSON.stringify(found) !== JSON.stringify(root.resolution)) root.resolution = found
  }

  function finishResolve(code, text) {
    var set = root.resolvingSet
    var again = root.resolveAgain
    root.resolvingSet = ""
    root.resolveAgain = false
    resolveWatchdog.stop()
    var answer = FolderModel.parseAnswer(code, text)
    if (!answer) {
      // It says nothing about any widget: what was known holds, and it asks
      // again, later each time.
      console.warn("Bar Folder: could not look up the widgets inside the folder")
      root.takeResolution(FolderModel.keptResolution(root.idSet, root.resolution))
      root.resolveFailures++
      var wait = FolderModel.retryDelay(root.resolveFailures)
      if (wait > 0) {
        resolveRetry.interval = wait
        resolveRetry.restart()
      }
      return
    }
    root.resolveFailures = 0
    // A run for ids that changed while it was busy is dropped
    // (FolderModel.finishRun), and the current ids are resolved.
    var found = FolderModel.finishRun(set, root.idSet, answer)
    if (found) {
      root.takeResolution(found)
      root.resolutionSet = set
    }
    if (!found || again) Qt.callLater(root.resolveWidgets, true)
  }

  // Asks anew, as if no run had failed before.
  function refreshResolution() {
    root.resolveFailures = 0
    root.resolveWidgets(true)
  }

  Process {
    id: resolver
    // Its exit status; -1 when it was killed or could not start.
    property int result: -1
    stdout: StdioCollector { id: resolverOutput; waitForEnd: true }
    onExited: function(exitCode, exitStatus) { resolver.result = exitStatus === 0 ? exitCode : -1 }
    // Also when it could not start at all, which emits no exited(). Its output
    // is complete by now.
    onRunningChanged: if (!resolver.running) root.finishResolve(resolver.result, resolverOutput.text)
  }

  Timer {
    id: resolveWatchdog
    interval: 30000
    onTriggered: if (resolver.running) resolver.running = false
  }

  Timer {
    id: resolveRetry
    onTriggered: root.resolveWidgets(true)
  }

  // The shell hands its bar config out anew with every change of shell.json,
  // whatever changed.
  Connections {
    target: root.bar ? root.bar.shell : null
    ignoreUnknownSignals: true
    function onBarConfigChanged() { resolveRefresh.restart() }
  }

  Timer {
    id: resolveRefresh
    interval: 1500
    onTriggered: root.refreshResolution()
  }

  // ---- settings of the widgets inside ---------------------------------------
  // A hosted widget saved its inline settings. They never go through the
  // shell's copy of shell.json, which may not show a layout change yet:
  // layout.sh `settings` writes them into that one tile of the current file,
  // under the lock every layout change takes, and only while the tile is still
  // in the folder with the settings the save started from (into its own
  // object when it is a further instance, else into widgetSettings[id]).
  // Saves run one at a time, oldest first (lib/FolderModel.js); the widget
  // reads what it saved until shell.json shows it. Once the tile has left the
  // folder, its saves are dropped.
  property var saves: FolderModel.saveQueue()

  function persistWidgetSettings(key, values) {
    var stored = FolderModel.settingsFor(root.folderItems, root.widgetSettings, key)
    if (stored === null) return
    root.saves = FolderModel.queueSave(root.saves, key, values, stored)
    root.runSaves()
  }

  function runSaves() {
    if (root.saves.job) return
    var step = FolderModel.nextSave(root.saves, root.folderItems)
    root.saves = step.queue
    var job = step.job
    if (!job) return
    var script = String(Qt.resolvedUrl("layout.sh")).replace(/^file:\/\//, "")
    // The settings go to its standard input, never on the command line, which
    // other local accounts can read in /proc. It runs in a session of its own
    // (setsid -f, waited for with -w): should this folder go away with its
    // bar, the save that has started still lands.
    saver.result = -1
    saver.command = ["setsid", "-f", "-w", script, "settings", job.id, "--from", String(job.from)]
    saver.stdinEnabled = true
    saver.running = true
    saver.write(JSON.stringify(job.payload))
    saver.stdinEnabled = false
    saveWatchdog.restart()
  }

  function finishSave(code) {
    if (!root.saves.job) return
    saveWatchdog.stop()
    root.saves = FolderModel.finishSave(root.saves, code, Date.now())
    Qt.callLater(root.runSaves)
  }

  function settleSaves() {
    var next = FolderModel.settleSaves(root.saves, root.folderItems, root.widgetSettings, Date.now())
    if (next !== root.saves) root.saves = next
  }

  onFolderItemsChanged: Qt.callLater(root.settleSaves)
  onWidgetSettingsChanged: Qt.callLater(root.settleSaves)

  Process {
    id: saver
    // layout.sh's exit status; -1 when it was killed or could not start.
    property int result: -1
    onExited: function(exitCode, exitStatus) { saver.result = exitStatus === 0 ? exitCode : -1 }
    // Also when it could not start at all, which emits no exited().
    onRunningChanged: if (!saver.running) root.finishSave(saver.result)
  }

  // A save that does not end (it waits for the lock, say) must not hold up
  // the ones behind it: after a while it counts as failed.
  Timer {
    id: saveWatchdog
    interval: 30000
    onTriggered: {
      if (saver.running) saver.running = false
      else root.finishSave(-1)
    }
  }

  // A save that landed is shown by shell.json once the shell has reloaded it.
  Timer {
    interval: 1000
    repeat: true
    running: FolderModel.savesSettling(root.saves)
    onTriggered: root.settleSaves()
  }

  function titleFor(item, host) {
    if (!item) return ""
    var id = String(item.id)
    if (root.labels && root.labels[id]) return String(root.labels[id])
    if (root.defaultLabels[id]) return root.defaultLabels[id]
    // A widget may name its tile, e.g. a tray widget that shows one app.
    var own = host && host.widget && typeof host.widget.tileTitle === "string" ? host.widget.tileTitle : ""
    if (own) return own
    return String(item.name || id)
  }

  function defaultTitles() {
    return root.defaultWidgets.map(function(id) { return root.defaultLabels[id] || id })
  }

  function activate(index, button) {
    var tile = root.tiles[index]
    var host = tile ? root.hostByKey(tile.key) : null
    if (!host) return
    host.press(button)
  }

  function moveCursor(dx, dy) {
    var count = root.tiles.length
    if (count === 0) return
    if (!root.cursorActive) {
      root.cursorActive = true
      return
    }
    var next = root.selectedIndex + dx + dy * root.columns
    root.selectedIndex = Math.max(0, Math.min(count - 1, next))
  }

  onIdSetChanged: resolveWidgets()
  onTilesChanged: Qt.callLater(root.syncServices)
  onResolutionSetChanged: Qt.callLater(root.syncServices)
  onFolderServiceChanged: {
    root.attachService(root.folderService)
    Qt.callLater(root.syncServices)
  }
  Component.onCompleted: {
    reservation.running = true
    resolveWidgets()
    slotScan.restart()
  }
  Component.onDestruction: {
    root.attachService(null)
    root.watchedSlots.forEach(root.unwatchSlot)
    if (root.recoveryName) Quickshell.execDetached([root.layoutScript, "discard", root.recoveryName])
  }

  // ---- layout changes -----------------------------------------------------

  // Runs layout.sh. `entry` is what moves, as JSON: the dragged bar entry, the
  // dragged tile. The folder itself travels by file instead.
  readonly property string layoutScript: String(Qt.resolvedUrl("layout.sh")).replace(/^file:\/\//, "")
  function runLayout(args, entry, more) {
    // Detached with a short delay: the bar applies its own drop (and may
    // rebuild this widget) first, and the edit must survive that rebuild.
    var command = ["sh", "-c", "sleep 0.35; exec \"$0\" \"$@\"", root.layoutScript].concat(args)
    if (entry === undefined) {
      Quickshell.execDetached(command)
      return
    }
    // Its settings travel in the environment, never as arguments: other local
    // accounts can read a process's arguments in /proc, not its environment.
    var environment = FolderModel.entryEnvironment(entry)
    if (environment) Quickshell.execDetached({ command: command, environment: Object.assign(environment, more) })
    else Quickshell.execDetached(["notify-send", "-a", "Bar Folder", "Bar Folder",
      "Could not change the bar layout: the settings to move are too large."])
  }

  // ---- bar icon -> folder ---------------------------------------------------
  // The bar has no drag API for widgets, but every module slot exposes
  // `dragSource`, `entry`, `moduleName` and `region`, and the MouseArea in it
  // that drags the widget reports every move of the pointer, the release and
  // a cancel. That tells when a widget is let go on top of this icon.
  //
  // The bar lets go of a drag (`dragSource` turns false) up to 180 ms after
  // the release, once the widget has glided to its place, or within the
  // release when motion is reduced. It also lets go without any release, when
  // the drag is cancelled or the layout changes under it. So a widget counts
  // as dropped here only when the button was released over the folder icon.

  property var barSlots: []
  property var barDragSlot: null
  // Kept apart from barDragSlot: the bar may rebuild its slots when it applies
  // its own drop, which nulls the slot reference before we see the release.
  property bool barDragging: false
  // "" when the dragged widget cannot go into the folder.
  property string barDragId: ""
  // The dragged layout entry as JSON. A widget that allows several instances
  // (e.g. one tray widget per icon) has several entries with the same id, and
  // only the dragged one may move into the folder. layout.sh gets it in its
  // environment (BAR_FOLDER_ENTRY).
  property string barDragEntry: ""
  // Where the pointer was last, in the coordinates of the bar's window.
  property var barDragPoint: null
  // Where it was on the folder icon (FolderModel.dropArea); null while it is
  // not over it.
  property var barDragArea: null
  // Where the folder icon was at the last look (pollBarDrag), and whether it
  // had not moved since the look before.
  property var barDragIcon: null
  property bool barDragIconRests: false
  property bool barDragReleased: false
  readonly property bool barDropHover: root.barDragArea !== null

  function isModuleSlot(item) {
    return !!item && ("dragSource" in item) && ("moduleName" in item) && ("region" in item)
  }

  function ownSlot() {
    var node = root.parent
    while (node) {
      if (root.isModuleSlot(node)) return node
      node = node.parent
    }
    return null
  }

  function collectBarSlots() {
    var own = root.ownSlot()
    if (!own) return
    var top = own
    while (top.parent) top = top.parent
    var found = []
    var queue = [top]
    for (var guard = 0; queue.length > 0 && guard < 5000; guard++) {
      var node = queue.shift()
      if (!node) continue
      if (root.isModuleSlot(node)) {
        found.push(node)
        // The widgets in the tray's drawer have slots of their own inside it.
        var widget = node.activeItem
        if (widget && "sectionHost" in widget && widget.sectionHost) queue.push(widget.sectionHost)
        continue
      }
      var kids = node.children
      if (kids) for (var i = 0; i < kids.length; i++) queue.push(kids[i])
    }
    root.barSlots = found
    for (var j = 0; j < found.length; j++) root.watchSlot(found[j])
  }

  // Slots being watched, with the handlers connected to them.
  property var watchedSlots: []

  function watchSlot(slot) {
    var alive = root.watchedSlots.filter(function(watch) { return !!watch.slot && !!watch.slot.parent })
    if (!slot || alive.some(function(watch) { return watch.slot === slot })) return
    var pointer = root.slotPointer(slot)
    var watch = {
      slot: slot,
      pointer: pointer,
      changed: function() { root.slotDragChanged(slot) },
      moved: function(mouse) {
        if (root.barDragging && root.barDragSlot === slot) root.trackBarDrag(pointer.mapToItem(null, mouse.x, mouse.y))
      },
      released: function() { root.barDragLetGo(slot, true) },
      canceled: function() { root.barDragLetGo(slot, false) }
    }
    slot.dragSourceChanged.connect(watch.changed)
    if (pointer) {
      pointer.positionChanged.connect(watch.moved)
      pointer.released.connect(watch.released)
      pointer.canceled.connect(watch.canceled)
    }
    root.watchedSlots = alive.concat([watch])
  }

  function unwatchSlot(watch) {
    try {
      watch.slot.dragSourceChanged.disconnect(watch.changed)
      if (!watch.pointer) return
      watch.pointer.positionChanged.disconnect(watch.moved)
      watch.pointer.released.disconnect(watch.released)
      watch.pointer.canceled.disconnect(watch.canceled)
    } catch (e) {
      // The slot is gone already.
    }
  }

  // The MouseArea of a slot that drags its widget.
  function slotPointer(slot) {
    var kids = slot ? slot.children : null
    if (!kids) return null
    for (var i = 0; i < kids.length; i++)
      if (kids[i] && ("dragging" in kids[i]) && ("pressedX" in kids[i])) return kids[i]
    return null
  }

  function slotDragChanged(slot) {
    if (slot === root.ownSlot()) return
    if (slot.dragSource === true) {
      root.startBarDrag(slot)
      return
    }
    if (!root.barDragging || root.barDragSlot !== slot) return
    // The bar is about to write its own drop, which may rebuild the slots, so
    // this is the moment to act on a release.
    if (root.barDragReleased) {
      root.finishBarDrag()
      return
    }
    // With the button still down, the bar dropped the drag by itself. Else a
    // release or a cancel is being handled right now, and barDragLetGo hears
    // of it next.
    var pointer = root.slotPointer(slot)
    if (!pointer || pointer.pressed) root.forgetBarDrag()
  }

  function startBarDrag(slot) {
    var id = String(slot.moduleName || "")
    var entry = slot.entry
    root.barDragging = true
    root.barDragReleased = false
    root.barDragSlot = slot
    // A custom module has no plugin the folder could load, and a folder never
    // goes into a folder.
    root.barDragId = id === root.moduleName || slot.customType || FolderModel.isCustomModule(entry) ? "" : id
    root.barDragEntry = entry && typeof entry === "object" ? JSON.stringify(entry) : ""
    root.barDragArea = null
    root.barDragIcon = null
    root.barDragIconRests = false
    var pointer = root.slotPointer(slot)
    root.barDragPoint = pointer ? pointer.mapToItem(null, pointer.mouseX, pointer.mouseY) : null
  }

  function trackBarDrag(point, look) {
    if (!root.barDragging || root.barDragReleased) return
    if (point) root.barDragPoint = point
    if (root.barDragId === "" || !root.barDragPoint) return
    var at = button.mapToItem(null, 0, 0)
    var icon = FolderModel.iconArea(at.x, at.y, button.width, button.height, !!root.bar && root.bar.vertical === true)
    var same = FolderModel.samePlace(icon, root.barDragIcon)
    if (look === true) {
      root.barDragIconRests = same
      root.barDragIcon = icon
    }
    root.barDragArea = FolderModel.dropArea(root.barDragArea, icon, root.barDragPoint, same && root.barDragIconRests)
  }

  function barDragLetGo(slot, released) {
    if (!root.barDragging || root.barDragSlot !== slot) return
    if (!released) root.forgetBarDrag()
    else {
      root.barDragReleased = true
      if (slot.dragSource !== true) root.finishBarDrag()
    }
  }

  function forgetBarDrag() {
    root.barDragging = false
    root.barDragReleased = false
    root.barDragSlot = null
    root.barDragId = ""
    root.barDragEntry = ""
    root.barDragPoint = null
    root.barDragArea = null
    root.barDragIcon = null
    root.barDragIconRests = false
  }

  function finishBarDrag() {
    var id = root.barDragId
    var entry = root.barDragEntry
    var dropped = root.barDropHover
    root.forgetBarDrag()
    if (!dropped || id === "") return
    // Any bar icon may come in, also one more of a widget already inside.
    if (entry !== "") root.runLayout(["absorb", id, "-1", "--entry-env"], entry)
    else root.runLayout(["absorb", id])
  }

  // ---- the folder icon off the bar --------------------------------------------
  // Prepare an empty 0600 file ahead of time. A new file made by FileView
  // alone could be world readable. Each instance has its own reservation.
  property string recoveryName: ""
  property bool recoveryWritten: false
  readonly property string recoveryDir: (Quickshell.env("XDG_STATE_HOME") || Quickshell.env("HOME") + "/.local/state")
    + "/omarchy/bar-folder/"
  Process {
    id: reservation
    command: [root.layoutScript, "reserve"]
    stdout: StdioCollector { id: reserved; waitForEnd: true }
    onExited: function(code, status) {
      var name = reserved.text.trim()
      if (code === 0 && status === 0 && /^entry-[A-Za-z0-9]{12}\.json$/.test(name)) root.recoveryName = name
    }
  }
  FileView {
    id: recovery
    preload: false
    printErrors: false
    blockWrites: true
    atomicWrites: true
    property bool wrote: false
    onSaved: recovery.wrote = true
    onSaveFailed: recovery.wrote = false
  }
  FileView {
    id: verify
    preload: false
    printErrors: false
    blockAllReads: true
    function matches(path, text) {
      verify.path = ""
      verify.path = path
      return verify.text() === text && verify.loaded
    }
  }

  function keepFolder(slot) {
    if (!root.recoveryName || !slot.entry || slot.entry.id !== root.moduleName) return false
    var path = root.recoveryDir + root.recoveryName
    if (!verify.matches(path, "")) return false
    var text = JSON.stringify(FolderModel.entryWithTiles(slot.entry, root.folderItems, root.saves))
    recovery.path = path
    recovery.wrote = false
    recovery.setText(text)
    root.recoveryWritten = recovery.wrote && verify.matches(path, text)
    return root.recoveryWritten
  }

  // In ModuleSlot.onReleased the pointer drops `dragging` *before* the bar
  // decides whether to remove the slot. There is still time to cancel, even
  // with no animation. Watch our own slot directly, not after the slot scan.
  Connections {
    readonly property var pointer: root.slotPointer(root.ownSlot())
    target: pointer
    function onDraggingChanged() {
      var slot = root.ownSlot()
      if (!slot || !slot.dragSource || pointer.dragging) return
      try {
        if (root.keepFolder(slot)) return
      } catch (e) {
        // Never log a setting or try to drag without a complete copy.
      }
      // Do not keep retrying an occupied or otherwise unusable file. Only
      // discard empty reservations; a write may have succeeded after all.
      pointer.canceled()
      if (root.recoveryName) Quickshell.execDetached([root.layoutScript, "discard", root.recoveryName])
      root.recoveryName = ""
      Quickshell.execDetached(["notify-send", "-a", "Bar Folder", "Bar Folder",
        "Drag canceled: could not save a private copy. See Recovery in the Bar Folder README."])
    }
  }
  Connections {
    readonly property var slot: root.ownSlot()
    target: slot
    function onDragSourceChanged() {
      if (slot.dragSource) {
        if (!root.recoveryName && !reservation.running) reservation.running = true
        return
      }
      if (slot.removalPending) root.putWidgetsBack(slot)
      else if (root.recoveryWritten) recovery.setText("") // just a move
      root.recoveryWritten = false
    }
  }

  function putWidgetsBack(slot) {
    // Do not rely on the animation, or on a particular pointer for the copy.
    if (!root.recoveryWritten && !root.keepFolder(slot)) {
      Quickshell.execDetached(["notify-send", "-a", "Bar Folder", "Bar Folder", "Could not save the folder before removal."])
      return
    }
    var name = root.recoveryName
    root.recoveryName = "" // never reuse a removal copy, even if restore fails
    var hasWidgets = root.folderItems.some(function(item) { return item.id !== "" && item.id.indexOf("builtin.") !== 0 })
    if (!hasWidgets) return
    var region = String(slot.region || "")
    var nth = root.slotPlace(slot, function(other) { return String(other.moduleName || "") === root.moduleName })
    var place = FolderModel.entryPlace(root.bar ? root.bar.layoutConfig : null, region, root.moduleName, nth)
    if (place.index < 0) {
      Quickshell.execDetached(["notify-send", "-a", "Bar Folder", "Bar Folder",
        "Could not find the folder's position. See Recovery in the Bar Folder README."])
      return
    }
    root.runLayout(["put-back", region, String(place.index), String(place.count), name])
  }

  // ---- places on the bar --------------------------------------------------------

  // The slot's place (from 0) along the bar among those of its section that
  // `alike` accepts. Slots at the same spot, as ones that show nothing are,
  // count in the order they were found in.
  function slotPlace(slot, alike) {
    var vertical = !!root.bar && root.bar.vertical === true
    function start(item) {
      var at = item.mapToItem(null, 0, 0)
      return vertical ? at.y : at.x
    }
    var own = root.barSlots.indexOf(slot)
    var place = 0
    for (var i = 0; i < root.barSlots.length; i++) {
      var other = root.barSlots[i]
      try {
        if (!other || other === slot || !other.parent || String(other.region) !== String(slot.region) || !alike(other)) continue
        var distance = start(other) - start(slot)
        if (distance < 0 || (distance === 0 && i < own)) place++
      } catch (e) {
      }
    }
    return place
  }

  // Which entry with the slot's id the slot shows, counted from 0 in bar
  // order, so a tile dropped next to one of several instances of a widget
  // lands next to that one. -1 when it cannot be told.
  function anchorPosition(slot) {
    var layout = root.bar ? root.bar.layoutConfig : null
    if (!slot || !layout) return -1
    var entry = slot.entry && typeof slot.entry === "object" ? slot.entry : String(slot.moduleName || "")
    var want = FolderModel.barEntryJson(entry)
    var place = root.slotPlace(slot, function(other) {
      return FolderModel.barEntryJson(other.entry && typeof other.entry === "object" ? other.entry : String(other.moduleName || "")) === want
    })
    return FolderModel.entryPosition(layout, String(slot.region || ""), entry, place)
  }

  property int idleTicks: 0

  function pollBarDrag() {
    var own = root.ownSlot()
    var active = null
    var stale = false
    for (var i = 0; i < root.barSlots.length; i++) {
      var slot = root.barSlots[i]
      try {
        if (!slot || !slot.parent) stale = true
        else if (slot !== own && slot.dragSource === true) active = slot
      } catch (e) {
        stale = true
      }
    }

    if (active) {
      if (!root.barDragging || root.barDragSlot !== active) root.startBarDrag(active)
      // The icon may have moved under a pointer that stands still.
      root.trackBarDrag(null, true)
      return
    }

    if (!root.barDragging) {
      // The bar recreates its slots whenever the layout changes, and the
      // layout signal does not reach third-party widgets reliably, so refresh
      // the list when an entry died and every couple of seconds while idle.
      root.idleTicks++
      if (stale || root.idleTicks >= 3) {
        root.idleTicks = 0
        root.collectBarSlots()
      }
      return
    }
    // The bar let go of the drag, and no signal said so: the slot went away.
    if (root.barDragReleased) root.finishBarDrag()
    else root.forgetBarDrag()
  }

  // A drag starts through the slots' dragSourceChanged signal (watchSlot), so
  // while idle this timer only keeps the slot list fresh and can tick slowly;
  // during a drag it keeps the drop highlight up to date.
  Timer {
    id: dragWatch
    interval: root.barDragging ? 30 : 600
    running: true
    repeat: true
    onTriggered: root.pollBarDrag()
  }

  // Slots are recreated whenever the layout changes.
  Timer {
    id: slotScan
    interval: 800
    onTriggered: root.collectBarSlots()
  }

  Connections {
    target: root.bar
    ignoreUnknownSignals: true
    function onLayoutConfigChanged() {
      Qt.callLater(root.collectBarSlots)
      slotScan.restart()
    }
  }

  // ---- tile -> bar -----------------------------------------------------------

  // The key of the tile being dragged, "" when none is.
  property string tileDragKey: ""
  // Keys of tiles already dragged out; hidden until the layout change lands
  // (the tiles change) or, should it fail, for a few seconds.
  property var pendingOut: []
  onTileShapeChanged: root.pendingOut = []
  property point tileDragPoint: Qt.point(0, 0)
  // null | { kind: "tile", key } | { kind: "bar", anchor, after, x, y, length } | { kind: "outside" }
  property var tileDropTarget: null

  // The slots on the bar itself. Those in the tray's drawer are clipped away
  // while it is shut, and covered by the tray's own slot while it is open. A
  // slot the bar disabled has no room beside a display notch and is not drawn.
  function stripSlots() {
    return root.barSlots.filter(function(slot) { return !!slot && slot.enabled !== false && String(slot.region) !== "tray" })
  }

  function barGeometry() {
    var window = button.QsWindow.window
    var position = root.bar ? root.bar.position : "top"
    var vertical = position === "left" || position === "right"
    var screenW = panel.width
    var screenH = panel.height
    var barW = window ? window.width : screenW
    var barH = window ? window.height : 0
    // Offset of the bar window inside the full-screen panel window.
    var ox = position === "right" ? screenW - barW : 0
    var oy = position === "bottom" ? screenH - barH : 0
    // Since Omarchy 4.5 the bar's window spans its whole screen (only the
    // strip is reserved and takes input), so the window's size no longer says
    // where the strip ends. The bar's own slots, the folder icon among them,
    // do: the strip runs from the screen edge to their far side.
    var lo = Infinity
    var hi = -Infinity
    var items = root.stripSlots().concat([button])
    for (var i = 0; i < items.length; i++) {
      var item = items[i]
      try {
        if (!item || !item.visible || item.width <= 0 || item.height <= 0) continue
        if (item !== button && window && root.bar && typeof root.bar.targetBelongsToWindow === "function"
            && !root.bar.targetBelongsToWindow(item, window)) continue
        var pos = item.mapToItem(null, 0, 0)
        var start = vertical ? pos.x : pos.y
        lo = Math.min(lo, start)
        hi = Math.max(hi, start + (vertical ? item.width : item.height))
      } catch (e) {
      }
    }
    var across = vertical ? barW : barH
    var reach = Style.space(6)
    var stripStart = 0
    var stripEnd = across
    if (hi > lo) {
      if (position === "top" || position === "left") stripEnd = Math.min(across, hi + reach)
      else stripStart = Math.max(0, lo - reach)
    }
    return {
      window: window, position: position, vertical: vertical, x: ox, y: oy, width: barW, height: barH,
      stripStart: stripStart, stripEnd: stripEnd
    }
  }

  function barDropAt(scene) {
    var geo = root.barGeometry()
    if (!geo.window) return null
    var along = geo.vertical ? scene.y - geo.y : scene.x - geo.x
    var cross = geo.vertical ? scene.x - geo.x : scene.y - geo.y
    var inBar = along >= 0 && along <= (geo.vertical ? geo.height : geo.width)
      && cross >= geo.stripStart && cross <= geo.stripEnd
    if (!inBar) return null

    var axis = geo.vertical ? scene.y - geo.y : scene.x - geo.x
    var best = null
    var bestDistance = Infinity
    var slots = root.stripSlots()
    for (var i = 0; i < slots.length; i++) {
      var slot = slots[i]
      try {
        if (!slot || !slot.moduleName || !slot.visible || slot.width <= 0 || slot.height <= 0) continue
        if (root.bar && typeof root.bar.targetBelongsToWindow === "function"
            && !root.bar.targetBelongsToWindow(slot, geo.window)) continue
        var pos = slot.mapToItem(null, 0, 0)
        var start = geo.vertical ? pos.y : pos.x
        var size = geo.vertical ? slot.height : slot.width
        var before = Math.abs(axis - start)
        var after = Math.abs(axis - (start + size))
        var distance = Math.min(before, after)
        if (distance < bestDistance) {
          bestDistance = distance
          best = {
            kind: "bar",
            anchor: String(slot.moduleName),
            slot: slot,
            after: after < before,
            along: (after < before ? start + size : start),
            cross: geo.vertical ? pos.x : pos.y,
            length: geo.vertical ? slot.width : slot.height
          }
        }
      } catch (e) {
      }
    }
    if (!best) return { kind: "outside" }
    best.nth = root.anchorPosition(best.slot)
    best.x = geo.vertical ? geo.x + best.cross : geo.x + best.along
    best.y = geo.vertical ? geo.y + best.along : geo.y + best.cross
    best.vertical = geo.vertical
    return best
  }

  function beginTileDrag(key) {
    root.tileDragKey = key
    root.tileDropTarget = null
    root.collectBarSlots()
  }

  function updateTileDrag(scene) {
    root.tileDragPoint = scene
    var bar = root.barDropAt(scene)
    if (bar) {
      root.tileDropTarget = bar
      return
    }
    var inGrid = grid.mapFromItem(null, scene.x, scene.y)
    var child = grid.childAt(inGrid.x, inGrid.y)
    if (child && ("tileKey" in child) && child.tileKey) {
      root.tileDropTarget = { kind: "tile", key: child.tileKey }
      return
    }
    var inCard = keyCatcher.mapFromItem(null, scene.x, scene.y)
    var margin = panel.padding + Style.space(4)
    var insideCard = inCard.x >= -margin && inCard.x <= keyCatcher.width + margin
      && inCard.y >= -margin && inCard.y <= keyCatcher.height + margin
    root.tileDropTarget = insideCard ? null : { kind: "outside" }
  }

  function finishTileDrag() {
    var key = root.tileDragKey
    var target = root.tileDropTarget
    root.tileDragKey = ""
    root.tileDropTarget = null
    var item = FolderModel.itemFor(root.folderItems, key)
    if (!item || !target) return
    // The dragged entry is named by its place in `widgets` (--from) and
    // travels itself in the environment (BAR_FOLDER_ENTRY), so layout.sh
    // moves that very entry, or nothing should the list have changed before
    // it runs. Several instances of a widget stay apart this way.
    // A tile whose widget saved settings that shell.json does not show yet
    // goes as it will be once they have landed.
    var from = ["--from", String(item.index), "--entry-env"]
    var entry = JSON.stringify(FolderModel.movedTile(root.saves, item))

    if (target.kind === "tile") {
      var onto = FolderModel.itemFor(root.folderItems, target.key)
      if (onto && onto.key !== key) root.runLayout(["reorder", item.id, String(onto.index)].concat(from), entry)
      return
    }
    // An icon that hides itself on the bar would look lost there, so layout.sh
    // says where it is. Only the widget in the folder knows: the one on the bar
    // is new and may need a moment to find out what it has to show. It gets the
    // name of the plugin, as the text of a notification is in the process list:
    // the title of the tile may be the user's own.
    var host = root.hostByKey(key)
    var tile = root.tileFor(key)
    var hiding = !!tile && !!host && host.hidesItself()
    var more = hiding ? { BAR_FOLDER_HIDING: FolderModel.noticeName(tile.name) } : {}
    root.pendingOut = root.pendingOut.concat([key])
    pendingOutReset.restart()
    if (target.kind === "bar") {
      // The id of a module of the user's own may be any text, so no argument.
      more.BAR_FOLDER_ANCHOR = target.anchor
      var args = ["release", item.id, "", target.after ? "after" : "before"]
      if (target.nth >= 0) args.push(String(target.nth))
      root.runLayout(args.concat(from), entry, more)
    } else {
      root.runLayout(["release", item.id].concat(from), entry, more)
    }
    // Omarchy draws notifications behind an open panel, so the folder makes room
    // for this one.
    if (hiding || root.tiles.length <= 1) root.close()
  }

  // A tile dragged out stays hidden (by key) until the new layout arrives;
  // should layout.sh fail (it says so in a notification), show it again.
  Timer {
    id: pendingOutReset
    interval: 5000
    onTriggered: root.pendingOut = []
  }

  function cancelTileDrag() {
    root.tileDragKey = ""
    root.tileDropTarget = null
  }

  onOpenedChanged: {
    if (!opened) return
    if (root.resolveFailures > 0) root.refreshResolution()
    for (var i = 0; i < hosts.count; i++) {
      var host = hosts.itemAt(i)
      if (host) host.refresh()
    }
    root.cursorActive = false
    root.selectedIndex = Math.max(0, Math.min(root.selectedIndex, root.tiles.length - 1))
  }

  // A tile's icon; the drag ghost uses it too. In this order: the glyph the
  // widget draws on the bar, its drawn bar icon (iconComponent), the `icons`
  // setting, a picture of its bar button, a generic glyph. Drawn icons and
  // pictures come in the tile's colors (HostedWidget.tileForeground).
  component TileIcon: Item {
    id: tileIcon

    property var host: null
    property bool failed: false
    property string override: ""
    property color glyphColor: Commons.Color.popups.text
    property real glyphSize: Style.font.iconLarge

    // From bar size to this icon's size: the ratio a glyph grows by.
    readonly property real barScale: glyphSize / Style.bar.iconFont
    readonly property string hostGlyph: !failed && host && host.glyph ? String(host.glyph) : ""
    // The font the widget draws its glyph with; some have an icon font of
    // their own.
    readonly property string glyphFamily: hostGlyph !== "" && host.glyphFamily ? String(host.glyphFamily)
      : (root.bar ? root.bar.fontFamily : Style.font.family)
    readonly property bool drawn: !failed && hostGlyph === "" && !!host && !!host.iconComponent
    readonly property bool pictured: !failed && hostGlyph === "" && !drawn && override === ""
      && !!host && host.snapshotUrl !== ""
    readonly property string glyph: {
      if (failed) return "󰀦"
      if (hostGlyph !== "") return hostGlyph
      if (drawn) return ""
      if (override !== "") return override
      return pictured ? "" : "󰐱"
    }

    Text {
      anchors.centerIn: parent
      visible: tileIcon.glyph !== "" && !words.visible
      text: tileIcon.glyph
      textFormat: Text.PlainText
      color: tileIcon.glyphColor
      font.family: tileIcon.glyphFamily
      font.pixelSize: tileIcon.glyphSize
    }

    // A button that says something (a clock, a temperature) rather than
    // showing one glyph: its text on up to two lines, as large as fits.
    Text {
      id: words
      anchors.centerIn: parent
      visible: tileIcon.glyph.length > 2
      width: tileIcon.width * 0.92
      height: tileIcon.height * 0.92
      horizontalAlignment: Text.AlignHCenter
      verticalAlignment: Text.AlignVCenter
      text: visible ? tileIcon.glyph : ""
      textFormat: Text.PlainText
      color: tileIcon.glyphColor
      font.family: tileIcon.glyphFamily
      font.pixelSize: tileIcon.glyphSize
      fontSizeMode: Text.Fit
      minimumPixelSize: 7
      wrapMode: Text.WordWrap
      maximumLineCount: 2
      elide: Text.ElideRight
    }

    // The widget's own bar icon, on the bar's icon canvas and scaled like a glyph.
    Loader {
      anchors.centerIn: parent
      active: tileIcon.drawn
      width: Style.bar.iconCanvas
      height: Style.bar.iconCanvas
      scale: tileIcon.barScale
      sourceComponent: tileIcon.drawn ? tileIcon.host.iconComponent : null
    }

    // A picture of the bar button at its bar size, scaled like a glyph. One of
    // a long button (a clock, say) is scaled until it fits.
    Image {
      readonly property size taken: tileIcon.pictured ? tileIcon.host.snapshotSize : Qt.size(0, 0)
      readonly property bool elongated: Math.max(taken.width, taken.height) > 1.6 * Math.min(taken.width, taken.height)
      readonly property real fit: elongated
        ? Math.min(tileIcon.barScale, tileIcon.width / taken.width, tileIcon.height / taken.height) : tileIcon.barScale
      anchors.centerIn: parent
      visible: tileIcon.pictured
      width: taken.width * fit
      height: taken.height * fit
      source: tileIcon.pictured ? tileIcon.host.snapshotUrl : ""
      fillMode: Image.PreserveAspectFit
      cache: false
      smooth: true
      mipmap: true
    }
  }

  IpcHandler {
    target: root.ipcTarget
    // There is a bar, and so a folder, on every monitor, but only one can
    // answer: the first, and the next one once that is gone. It passes the
    // call on to the folder the user means.
    enabled: !!root.bar && (!root.attachedService || root.attachedService.folders[0] === root)

    function open(): void { root.meantFolder().open() }
    function close(): void { root.meantFolder().close() }
    function show(): void { root.meantFolder().open() }
    function hide(): void { root.meantFolder().close() }
    function toggle(): void { root.meantFolder().toggle() }
    // Toggle a hosted widget's own panel, e.g. from a hotkey.
    function toggleWidget(id: string): string {
      var host = root.meantHost(id)
      if (!host) return "unknown"
      host.toggle()
      return id
    }
    function openWidget(id: string): string {
      var host = root.meantHost(id)
      if (!host) return "unknown"
      host.open()
      return id
    }
    function closeWidget(id: string): string {
      var host = root.meantHost(id)
      if (!host) return "unknown"
      host.close()
      return id
    }
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  // Drop highlight while a bar widget is being dragged.
  Rectangle {
    anchors.centerIn: button
    width: button.width
    height: Math.min(button.height, Style.bar.iconSlot)
    radius: Style.cornerRadius > 0 ? height / 2 : 0
    visible: root.barDragging && root.barDragId !== ""
    color: Util.alpha(Commons.Color.accent, root.barDropHover ? 0.35 : 0.12)
    border.width: root.barDropHover ? Math.max(1, Style.space(1)) : 0
    border.color: Commons.Color.accent

    Behavior on color { ColorAnimation { duration: 90 } }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    z: 1
    bar: root.bar
    text: root.opened ? String(root.setting("iconOpen", "\udb83\uddcf")) : String(root.setting("icon", "\udb80\ude56"))
    tooltipText: "Bar Folder"
    onPressed: function(b) { root.toggle() }
  }

  // Widgets inside the folder live here: zero width and clipped, centred on
  // the icon so their popups open where the folder's own panel does.
  Item {
    id: hostLayer
    anchors.centerIn: button
    width: 0
    height: button.height
    clip: true

    // One widget per tile, under the tile's key, in a fixed order: a reorder
    // or a change of settings keeps every widget, a tile that comes or goes
    // adds or removes only its own.
    Repeater {
      id: hosts
      model: ScriptModel { values: root.hostSpecs }
      onItemAdded: root.hostsRevision++
      onItemRemoved: root.hostsRevision++

      delegate: HostedWidget {
        id: hosted
        anchors.fill: parent
        folderService: root.folderService
        barConfigJson: root.barConfigJson
        realBar: root.bar
        showing: root.opened
        widgetSettings: root.settingsFor(hosted.widgetKey)
        onSettingsPersisted: function(id, values) { root.persistWidgetSettings(hosted.widgetKey, values) }
        onCloseFolderRequested: root.close()
      }
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Math.max(Style.space(220), grid.implicitWidth, setupButtons.implicitWidth)
      + panel.padding * 2 + Border.left(panel.borderSpec) + Border.right(panel.borderSpec))
    contentHeight: panel.fittedContentHeight(content.implicitHeight, Style.space(640))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onMoveRequested: function(dx, dy) { root.moveCursor(dx, dy) }
      onActivateRequested: {
        if (!root.configured) root.runLayout(["setup"].concat(root.defaultWidgets))
        else if (root.cursorActive) root.activate(root.selectedIndex, Qt.LeftButton)
      }
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }

      Column {
        id: content
        width: parent.width
        spacing: Style.space(10)

        Text {
          text: "Bar Folder"
          color: Commons.Color.popups.text
          font.family: root.bar ? root.bar.fontFamily : Style.font.family
          font.pixelSize: Style.font.title
          font.bold: true
        }

        // First run: nothing is moved until the user says so.
        Column {
          visible: !root.configured
          width: parent.width
          spacing: Style.space(10)

          Text {
            width: parent.width
            wrapMode: Text.WordWrap
            text: "Keep your bar tidy. Move these icons into the folder? You can drag icons in and out at any time."
            color: Commons.Color.popups.text
            opacity: 0.8
            font.family: root.bar ? root.bar.fontFamily : Style.font.family
            font.pixelSize: Style.font.bodySmall
          }

          Text {
            width: parent.width
            wrapMode: Text.WordWrap
            text: root.defaultTitles().join("  ·  ")
            textFormat: Text.PlainText
            color: Commons.Color.popups.text
            font.family: root.bar ? root.bar.fontFamily : Style.font.family
            font.pixelSize: Style.font.bodySmall
            font.bold: true
          }

          Row {
            id: setupButtons
            spacing: Style.space(8)

            Button {
              text: "Move into folder"
              bordered: true
              active: true
              fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
              onClicked: root.runLayout(["setup"].concat(root.defaultWidgets))
            }

            Button {
              text: "Start empty"
              bordered: true
              fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
              onClicked: root.runLayout(["setup"])
            }
          }
        }

        Text {
          visible: root.configured && root.folderItems.length === 0
          width: parent.width
          wrapMode: Text.WordWrap
          text: "The folder is empty. Drag an icon from the bar onto the folder icon to add it."
          color: Commons.Color.popups.text
          opacity: 0.7
          font.family: root.bar ? root.bar.fontFamily : Style.font.family
          font.pixelSize: Style.font.bodySmall
        }

        Grid {
          id: grid
          visible: root.configured
          columns: root.columns
          spacing: root.tileGap

          Repeater {
            model: root.tileKeys

            delegate: Rectangle {
              id: tile

              // The tile's key; `index` is its place among the tiles.
              required property string modelData
              required property int index
              readonly property string tileKey: modelData
              readonly property var info: root.tileFor(tile.tileKey)

              readonly property var host: { root.hostsRevision; return root.hostByKey(tile.tileKey) }
              readonly property bool failed: !host || host.failed
              readonly property bool highlighted: mouse.containsMouse
                || (root.cursorActive && root.selectedIndex === tile.index)
              readonly property bool lit: !!host && (host.active || host.opened)
              readonly property bool dimmed: !tile.failed && host.dimmed && !tile.lit
              readonly property string title: root.titleFor(tile.info, tile.host)
              readonly property string status: tile.failed ? "Failed to load" : root.statusLine(host.status, tile.title)

              readonly property bool dragged: root.tileDragKey === tile.tileKey
              readonly property bool dropTarget: !!root.tileDropTarget && root.tileDropTarget.kind === "tile"
                && root.tileDropTarget.key === tile.tileKey && root.tileDragKey !== tile.tileKey
              // The dragged tile takes this tile's place: it lands after it
              // when it comes from further back, before it otherwise.
              readonly property bool dropAfter: tile.dropTarget && root.tilePosition(root.tileDragKey) < tile.index

              visible: root.pendingOut.indexOf(tile.tileKey) === -1
              width: root.tileWidth
              height: root.tileHeight
              clip: true
              radius: Style.cornerRadius
              opacity: tile.dragged ? 0.35 : 1
              color: Util.alpha(Commons.Color.popups.text, tile.highlighted && root.tileDragKey === "" ? 0.13 : 0.06)
              border.width: root.cursorActive && root.selectedIndex === tile.index ? Math.max(1, Style.space(1)) : 0
              border.color: Commons.Color.accent

              Behavior on color { ColorAnimation { duration: 120 } }

              // The tiles are built anew when the folder changes, also under a
              // drag, which then ends here.
              Component.onDestruction: if (mouse.dragging) root.cancelTileDrag()

              // Where the dragged tile will land.
              Rectangle {
                z: 2
                visible: tile.dropTarget
                width: Math.max(3, Style.space(4))
                height: parent.height - Style.space(12)
                anchors.verticalCenter: parent.verticalCenter
                x: tile.dropAfter ? parent.width - width - Style.space(3) : Style.space(3)
                radius: width / 2
                color: Commons.Color.accent
              }

              Rectangle {
                id: badge
                anchors.left: parent.left
                anchors.leftMargin: Style.space(10)
                anchors.verticalCenter: parent.verticalCenter
                width: Style.space(34)
                height: width
                radius: Style.cornerRadius > 0 ? width / 2 : 0
                color: tile.lit ? Commons.Color.accent : Util.alpha(Commons.Color.popups.text, 0.12)

                Behavior on color { ColorAnimation { duration: 120 } }

                TileIcon {
                  anchors.fill: parent
                  host: tile.host
                  failed: tile.failed
                  override: tile.info && root.icons && root.icons[tile.info.id] ? String(root.icons[tile.info.id]) : ""
                  glyphColor: tile.failed ? Commons.Color.urgent : (tile.lit ? Commons.Color.popups.background : Commons.Color.popups.text)
                  glyphSize: Style.font.iconLarge
                  opacity: tile.dimmed ? 0.45 : 1
                }
              }

              Column {
                anchors.left: badge.right
                anchors.leftMargin: Style.space(10)
                anchors.right: parent.right
                anchors.rightMargin: Style.space(8)
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(1)

                Text {
                  width: parent.width
                  text: tile.title
                  textFormat: Text.PlainText
                  wrapMode: Text.NoWrap
                  maximumLineCount: 1
                  elide: Text.ElideRight
                  color: Commons.Color.popups.text
                  font.family: root.bar ? root.bar.fontFamily : Style.font.family
                  font.pixelSize: Style.font.body
                  font.bold: true
                }

                Text {
                  width: parent.width
                  visible: text !== ""
                  text: tile.status
                  textFormat: Text.PlainText
                  wrapMode: Text.NoWrap
                  maximumLineCount: 1
                  elide: Text.ElideRight
                  color: Commons.Color.popups.text
                  opacity: 0.65
                  font.family: root.bar ? root.bar.fontFamily : Style.font.family
                  font.pixelSize: Style.font.caption
                }
              }

              MouseArea {
                id: mouse
                anchors.fill: parent
                hoverEnabled: true
                acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
                preventStealing: true
                cursorShape: dragging ? Qt.ClosedHandCursor : (tile.failed ? Qt.ArrowCursor : Qt.PointingHandCursor)

                property real pressX: 0
                property real pressY: 0
                property bool dragging: false
                property bool justDragged: false

                onEntered: root.selectedIndex = tile.index
                onPressed: function(event) {
                  pressX = event.x
                  pressY = event.y
                  dragging = false
                  justDragged = false
                }
                onPositionChanged: function(event) {
                  if (!(event.buttons & Qt.LeftButton)) return
                  if (!dragging && Math.abs(event.x - pressX) + Math.abs(event.y - pressY) >= Style.space(8)) {
                    dragging = true
                    root.beginTileDrag(tile.tileKey)
                  }
                  if (dragging) root.updateTileDrag(mouse.mapToItem(null, event.x, event.y))
                }
                onReleased: function(event) {
                  if (!dragging) return
                  dragging = false
                  justDragged = true
                  root.finishTileDrag()
                }
                onCanceled: {
                  if (dragging) root.cancelTileDrag()
                  dragging = false
                }
                onClicked: function(event) {
                  if (justDragged) {
                    justDragged = false
                    return
                  }
                  if (tile.host) tile.host.press(event.button)
                }
                onWheel: function(event) { if (tile.host) tile.host.wheel(event.angleDelta.y) }
              }
            }
          }
        }

        // Hint under the tiles.
        Text {
          width: parent.width
          visible: root.configured && root.tiles.length > 0
          horizontalAlignment: Text.AlignHCenter
          elide: Text.ElideRight
          text: {
            if (root.tileDragKey === "") return "Drag tiles to reorder or out to the bar"
            var target = root.tileDropTarget
            if (target && target.kind === "tile") return target.key === root.tileDragKey ? "Drop on another tile to move it there" : "Drop to move it here"
            if (target && (target.kind === "bar" || target.kind === "outside")) return "Drop to put it back on the bar"
            return "Drop on a tile to move it there, or on the bar to take it out"
          }
          color: Commons.Color.popups.text
          opacity: 0.45
          font.family: root.bar ? root.bar.fontFamily : Style.font.family
          font.pixelSize: Style.font.caption
        }
      }

      // Insertion marker drawn over the bar while a tile is dragged onto it.
      Rectangle {
        readonly property var target: root.tileDropTarget
        readonly property point at: target && target.kind === "bar"
          ? keyCatcher.mapFromItem(null, target.x, target.y) : Qt.point(0, 0)
        visible: root.tileDragKey !== "" && !!target && target.kind === "bar"
        z: 100
        color: Commons.Color.accent
        width: target && target.vertical ? target.length : Math.max(2, Style.space(2))
        height: target && target.vertical ? Math.max(2, Style.space(2)) : (target ? target.length : 0)
        x: target && target.vertical ? at.x : at.x - width / 2
        y: target && target.vertical ? at.y - height / 2 : at.y
        radius: 1
      }

      // Drag ghost.
      Rectangle {
        readonly property point at: keyCatcher.mapFromItem(null, root.tileDragPoint.x, root.tileDragPoint.y)
        readonly property var item: root.tileDragKey !== "" ? root.tileFor(root.tileDragKey) : null
        readonly property var host: { root.hostsRevision; return root.tileDragKey !== "" ? root.hostByKey(root.tileDragKey) : null }
        readonly property bool leaving: !!root.tileDropTarget && root.tileDropTarget.kind !== "tile"
        visible: !!item
        z: 101
        // Below and right of the pointer, so the bar insertion marker stays visible.
        x: at.x + Style.space(14)
        y: at.y + Style.space(18)
        width: ghostRow.implicitWidth + Style.space(16)
        height: Style.space(34)
        radius: Style.cornerRadius
        color: Commons.Color.popups.background
        border.width: Math.max(1, Style.space(1))
        border.color: Commons.Color.accent
        opacity: 0.95

        Row {
          id: ghostRow
          anchors.centerIn: parent
          spacing: Style.space(8)

          TileIcon {
            readonly property var ghost: parent.parent
            anchors.verticalCenter: parent.verticalCenter
            width: Math.ceil(Style.font.icon * 1.4)
            height: width
            host: ghost.host
            failed: !ghost.host || ghost.host.failed
            override: ghost.item && root.icons && root.icons[ghost.item.id] ? String(root.icons[ghost.item.id]) : ""
            glyphColor: Commons.Color.popups.text
            glyphSize: Style.font.icon
          }

          Text {
            anchors.verticalCenter: parent.verticalCenter
            text: {
              var ghost = parent.parent
              var title = root.titleFor(ghost.item, ghost.host)
              if (!ghost.leaving) return title
              return ghost.item && ghost.item.builtin ? title + "  \u2192 remove" : title + "  \u2192 bar"
            }
            textFormat: Text.PlainText
            color: Commons.Color.popups.text
            font.family: root.bar ? root.bar.fontFamily : Style.font.family
            font.pixelSize: Style.font.bodySmall
            font.bold: true
          }
        }
      }
    }
  }
}
