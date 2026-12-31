import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import "lib/FolderModel.js" as FolderModel

// One widget inside Bar Folder. A bar widget is instantiated from its own
// entry point, invisible and zero-width underneath the folder icon, so its
// popup still anchors to the bar right where the user clicked. The tile in
// the folder panel drives it through the click target the widget registers.
//
// `builtin.notifications` has no bar widget in Omarchy; it is implemented
// here on top of the shell's `notifications` IPC target.
//
// The widget finds the bar and the shell it knows from the bar (hostBar and
// hostShell below), and they let it do what it may do there, no more.
Item {
  id: root

  // One delegate per hostSpecs string. Pin the spec before loading the
  // widget: neither an edit to modelData nor a write through parent can
  // switch its service, tile key or privileges while it runs.
  required property string modelData
  readonly property var readSpec: FolderModel.pinHost()
  readonly property var identity: readSpec(modelData)
  readonly property string widgetId: identity.id || ""
  // The folder tile this widget stands for. Bar Folder hands it the settings
  // stored under that key and saves what it persists there, never by position.
  readonly property string widgetKey: identity.key || ""
  // The plugin that implements the widget; differs from widgetId when an
  // enabled local clone stands in for a built-in.
  readonly property string pluginId: identity.pluginId || widgetId
  readonly property url source: identity.url || ""
  readonly property bool builtin: identity.builtin === true
  // What the lookup says about that plugin: whether it comes with Omarchy,
  // the built-in it is a clone of, whether it has a panel, overlay or menu
  // besides its widget, and whether it works only on the bar.
  readonly property bool firstParty: identity.firstParty === true
  readonly property string clonedFrom: identity.clonedFrom || ""
  readonly property bool ownPanel: identity.loader === true
  readonly property bool barOnly: identity.barOnly === true
  // The folder's own bar facade; popout coordination goes through it so
  // opening a hosted popup closes the folder panel and vice versa.
  property var realBar: null
  // null once the tile has left the folder: the widget keeps what it has.
  property var widgetSettings: ({})
  // Bar Folder's service, which runs what hosted plugins have besides their
  // widget, and knows the folders on the other monitors.
  property var folderService: null
  // The id of Bar Folder's own entry on the bar, and the bar's configuration
  // (FolderModel.barConfigJson).
  readonly property string folderId: "io.github.arikisonfire.bar-folder"
  property string barConfigJson: ""

  signal settingsPersisted(string widgetId, var settings)
  signal closeFolderRequested()

  readonly property var widget: loader.item
  readonly property bool failed: !builtin && (String(source) === "" || loader.status === Loader.Error)
  // Set by Bar Folder while its panel (and so this widget's tile) is open.
  property bool showing: false
  // The buttons the widget registers with its bar.
  property var targets: []
  // A visible item inside the widget that offers triggerPress without being
  // registered, e.g. a tray icon; see scanTree().
  property var treeTarget: null

  // The test the bar applies before it presses a button (Bar.qml,
  // moduleTargetClickable).
  function clickable(target) {
    return !!target
      && target.visible !== false
      && target.opacity !== 0
      && target.interactive !== false
      && target.pressable !== false
      && target.concealed !== true
      && typeof target.triggerPress === "function"
  }

  // The button the tile stands for, in this order:
  //   1. a registered button the bar itself would press;
  //   2. a visible item in the widget that offers triggerPress (a tray icon);
  //   3. a registered button that is only hidden for now: concealed, or hidden
  //      by the widget itself, as icons shown only at night or while active are.
  // A button in a part of the widget that is not shown at all, such as the
  // chevron of a closed drawer, never stands for the widget: its glyph and its
  // click would be the wrong ones.
  readonly property var primaryTarget: {
    var list = targets
    var i
    for (i = 0; i < list.length; i++) if (clickable(list[i])) return list[i]
    var found = treeTarget
    if (found && clickable(found)) return found
    for (i = 0; i < list.length; i++) {
      var target = list[i]
      if (!target || typeof target.triggerPress !== "function") continue
      if (target.visible !== false) return target
      if (target.parent && target.parent.visible !== false) return target
    }
    return null
  }

  // Finds the first visible item in the widget that can be pressed like a bar
  // button. Run on load, when the folder opens and when the widget changes
  // size (a tray icon appearing, say), not as a binding: it walks the tree.
  function scanTree() {
    var item = loader.item
    if (root.builtin || !item) {
      root.treeTarget = null
      return
    }
    var queue = [item]
    for (var seen = 0; queue.length > 0 && seen < 600; seen++) {
      var node = queue.shift()
      if (!node || node.visible === false) continue
      if (node !== item && root.clickable(node)) {
        root.treeTarget = node
        return
      }
      var kids = node.children
      if (kids) for (var i = 0; i < kids.length; i++) queue.push(kids[i])
    }
    root.treeTarget = null
  }

  Timer {
    id: treeScan
    interval: 250
    onTriggered: root.scanTree()
  }

  Connections {
    target: root.widget
    ignoreUnknownSignals: true
    function onImplicitWidthChanged() { treeScan.restart() }
    function onImplicitHeightChanged() { treeScan.restart() }
  }

  onTargetsChanged: treeScan.restart()

  // Whether the bar would show nothing for the widget at the moment: it gives
  // no room to one that hides itself, as a night light may by day, or that has
  // no size (Bar.qml, widgetWidth and widgetHeight). The folder has a tile for
  // it all the same.
  function hidesItself() {
    if (!widget || !loader.visible) return false
    var vertical = !!root.realBar && root.realBar.vertical === true
    return !widget.visible || !(widget.implicitHeight > 0) || !(vertical || widget.implicitWidth > 0)
  }

  readonly property bool labelled: !!primaryTarget && typeof primaryTarget.text === "string" && primaryTarget.text !== ""
  readonly property var glyphItem: primaryTarget && !labelled ? glyphItemIn(primaryTarget, 0) : null
  readonly property string glyph: {
    if (widgetId === "builtin.notifications") return notifications.dnd ? "󰂛" : "󰂚"
    if (labelled) return primaryTarget.text
    return glyphItem ? glyphItem.text.trim() : ""
  }
  // The font the widget draws that glyph with.
  readonly property string glyphFamily: {
    if (labelled) return typeof primaryTarget.fontFamily === "string" ? primaryTarget.fontFamily : ""
    return glyphItem ? String(glyphItem.font.family || "") : ""
  }

  // Widgets that paint their own label (no `text` on the button) usually
  // still draw a one-character icon somewhere inside; use the first one.
  function glyphItemIn(item, depth) {
    if (!item || depth > 6) return null
    var kids = item.children
    if (!kids) return null
    for (var i = 0; i < kids.length; i++) {
      var kid = kids[i]
      if (!kid || kid.visible === false) continue
      if (typeof kid.text === "string" && kid.font !== undefined) {
        var text = kid.text.trim()
        if (text.length > 0 && text.length <= 2) return kid
      }
      var nested = glyphItemIn(kid, depth + 1)
      if (nested) return nested
    }
    return null
  }
  readonly property bool active: {
    if (widgetId === "builtin.notifications") return notifications.dnd
    return primaryTarget ? primaryTarget.active === true : false
  }
  // Widgets that draw their bar icon (a logo, say) rather than use a glyph;
  // the tile shows that drawing when there is no glyph to find.
  readonly property var iconComponent: primaryTarget && primaryTarget.iconComponent ? primaryTarget.iconComponent : null
  // Greyed out on the bar, the stock "off" look; the tile follows.
  readonly property bool dimmed: primaryTarget ? primaryTarget.dimmed === true : false
  readonly property bool opened: widget ? widget.opened === true : false
  // The tile stands for this widget, so the widget draws its icon in the
  // tile's colors: hostBar.barForeground below, which bar icons draw with.
  // On the bar it is a contrast color for the bar background; here the
  // background is the tile, accent-colored while the widget is lit.
  readonly property color tileForeground: (active || opened) ? Commons.Color.popups.background : Commons.Color.popups.text

  // Last resort for a button that draws neither a glyph nor an iconComponent
  // (an image, say): a picture of it. It is taken in the bar's window, as the
  // tiles live in another window (the folder panel), and refreshed while the
  // folder is open. The result object keeps the picture alive.
  readonly property bool wantsSnapshot: !builtin && !!primaryTarget && !glyph && !iconComponent
    && primaryTarget.width > 0 && primaryTarget.height > 0
    && typeof primaryTarget.grabToImage === "function"
  property var snapshot: null
  readonly property string snapshotUrl: snapshot && wantsSnapshot ? String(snapshot.url) : ""
  // Bar size of the pictured button, so the tile can scale it like a glyph.
  readonly property size snapshotSize: primaryTarget && wantsSnapshot
    ? Qt.size(primaryTarget.width, primaryTarget.height) : Qt.size(0, 0)

  function takeSnapshot() {
    var target = root.primaryTarget
    if (!root.wantsSnapshot || !target) {
      root.snapshot = null
      return
    }
    target.grabToImage(function(result) {
      if (root.primaryTarget === target) root.snapshot = result
    }, Qt.size(Math.ceil(target.width * 4), Math.ceil(target.height * 4)))
  }

  onWantsSnapshotChanged: Qt.callLater(root.takeSnapshot)
  onShowingChanged: if (showing) Qt.callLater(root.takeSnapshot)

  Timer {
    interval: 1500
    repeat: true
    running: root.showing && root.wantsSnapshot
    onTriggered: root.takeSnapshot()
  }
  readonly property string status: {
    if (widgetId === "builtin.notifications") return notifications.dnd ? "Do Not Disturb" : "On"
    if (barOnly) return "Only on the bar"
    if (primaryTarget && primaryTarget.tooltipText) return String(primaryTarget.tooltipText)
    if (!widget) return ""
    if (typeof widget.heroStatusText === "string" && widget.heroStatusText) return widget.heroStatusText
    if (widget.brightnessAvailable === true && typeof widget.brightnessPercent === "number")
      return "Brightness " + widget.brightnessPercent + "%"
    return ""
  }

  function refresh() {
    if (widgetId === "builtin.notifications") notifications.call("isDnd")
    else root.scanTree()
  }

  // A button may end up pressing itself again, by asking for its own widget
  // to be opened, say. That second press goes nowhere.
  property bool pressing: false

  function press(button) {
    if (widgetId === "builtin.notifications") {
      if (button === Qt.LeftButton) {
        notifications.call("toggleDnd")
      } else {
        notifications.call("showHistory")
        root.closeFolderRequested()
      }
      return true
    }
    if (!primaryTarget) root.scanTree()
    var target = primaryTarget
    if (target) {
      if (root.pressing) return false
      root.pressing = true
      try {
        target.triggerPress(button)
      } finally {
        root.pressing = false
      }
      return true
    }
    if (button !== Qt.LeftButton) return false
    return toggle()
  }

  // This widget in every folder: there is a bar on each monitor, and a folder
  // may hold several of one widget.
  function copies() {
    var hosts = root.folderService && typeof root.folderService.hostsOf === "function"
      ? root.folderService.hostsOf(root.widgetId) : []
    return hosts.indexOf(root) === -1 ? hosts.concat([root]) : hosts
  }

  // Whether the panel is open that a call of the plugin for itself is about.
  function ownOpen() {
    if (root.ownPanel && root.folderService && root.folderService.hasPanel(root.pluginId))
      return root.folderService.panelOpen(root.pluginId)
    return root.copies().some(function(host) { return host.opened })
  }

  // A call of the plugin for itself (`summon`, `hide` or `toggle`), answered as
  // the shell answers it. A plugin with a panel or overlay of its own means
  // that one: FolderService runs it, or the shell when the plugin is enabled
  // there. Any other means its widget. That opens and closes what the widget
  // offers for it and never presses its button, which may be what made the
  // call; closing goes for every copy.
  function callOwn(method, payload) {
    if (root.ownPanel) {
      var done = root.folderService && root.folderService.hasPanel(root.pluginId)
        ? root.folderService.callPanel(root.pluginId, method, payload)
        : root.execShell(method, root.pluginId, payload)
      if (done && method !== "hide") root.closeFolderRequested()
      return done
    }
    var action = method === "toggle" ? (root.ownOpen() ? "hide" : "summon") : method
    if (action === "summon") {
      if (!widget || typeof widget.open !== "function") return false
      widget.open()
      return true
    }
    if (action !== "hide") return false
    var closed = false
    root.copies().forEach(function(host) {
      if (!host.widget || typeof host.widget.close !== "function") return
      host.widget.close()
      closed = true
    })
    return closed
  }

  function wheel(delta) {
    if (primaryTarget && typeof primaryTarget.wheelMoved === "function") primaryTarget.wheelMoved(delta)
  }

  // What the widget itself opens comes first, then the plugin's own panel.
  function open() {
    if (widgetId === "builtin.notifications") return press(Qt.RightButton)
    if (!widget) return false
    if (typeof widget.open === "function") { widget.open(); return true }
    return root.ownPanel ? root.callOwn("summon") : press(Qt.LeftButton)
  }

  function close() {
    if (widget && typeof widget.close === "function") widget.close()
    else if (widget && root.ownPanel) root.callOwn("hide")
  }

  function toggle() {
    if (widgetId === "builtin.notifications") return press(Qt.LeftButton)
    if (!widget) return false
    if (typeof widget.togglePanel === "function") { widget.togglePanel(); return true }
    if (typeof widget.toggle === "function") { widget.toggle(); return true }
    if (typeof widget.open === "function" && typeof widget.close === "function") {
      if (opened) widget.close()
      else widget.open()
      return true
    }
    return root.ownPanel && root.callOwn("toggle")
  }

  // A call for another plugin (the network widget opening the Wi-Fi share
  // card, say) goes to the shell's IPC registry in this process, the way
  // omarchy-shell delivers it. So its payload, such as a Wi-Fi name, never
  // becomes a process argument that other local accounts could read in /proc.
  // Without the registry (before Omarchy 4.5) omarchy-shell gets the call
  // without its payload.
  function execShell(method, id, payload) {
    var target = String(id || "")
    var args = [target]
    if (method !== "hide") args.push(payload === undefined || payload === null || payload === "" ? "{}" : String(payload))
    try {
      var result = Commons.IpcRegistry.call("shell", method, args)
      if (result && result.ran) return method === "summon" ? result.output === "ok" : true
    } catch (e) {
    }
    Quickshell.execDetached(["omarchy-shell", "-q", "shell", method, target])
    return true
  }

  // Do Not Disturb state for the built-in notifications tile.
  QtObject {
    id: notifications

    property bool dnd: false
    // Calls that wait for the one that runs, in order.
    property var waiting: []

    function take(output) {
      var state = String(output || "").trim()
      if (state === "on" || state === "off") notifications.dnd = state === "on"
    }

    // The shell answers in this process (since Omarchy 4.5), otherwise
    // omarchy-shell asks it, one call after the other.
    function call(method) {
      if (root.widgetId !== "builtin.notifications") return
      try {
        var result = Commons.IpcRegistry.call("notifications", method, [])
        if (result && result.ran) {
          notifications.take(result.output)
          return
        }
      } catch (e) {
      }
      if (notificationProc.running) {
        if (notifications.waiting.length < 8) notifications.waiting = notifications.waiting.concat([method])
        return
      }
      notificationProc.command = ["omarchy-shell", "notifications", method]
      notificationProc.running = true
    }
  }

  Process {
    id: notificationProc

    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: notifications.take(text)
    }
    onRunningChanged: {
      if (running || notifications.waiting.length === 0) return
      var next = notifications.waiting[0]
      notifications.waiting = notifications.waiting.slice(1)
      Qt.callLater(notifications.call, next)
    }
  }

  Component.onCompleted: refresh()

  // Shell facade scoped to the hosted widget, like the one the shell hands a
  // widget on the bar: its own id maps onto the hosted instance, settings land
  // in the folder entry, and calls for other plugins go through only as far as
  // the shell would let them (FolderModel.mayCall).
  QtObject {
    id: hostShell

    readonly property string pluginId: root.widgetId
    // No handle to the folder's own shell API or bar: through it a hosted
    // plugin could reach the folder's settings and other plugins' services.
    readonly property var barConfig: FolderModel.barConfigFor(root.barConfigJson, root.folderId, root.widgetId, root.pluginId)
    readonly property var idleConfig: ({})
    readonly property var appLibrary: null
    readonly property var bar: hostBarState
    readonly property bool sessionLocked: hostBar.sessionLocked

    function owns(id) { return FolderModel.isSelf(root.identity, id) }
    // Only the hosted plugin's own service, as the shell's scoped API does.
    // Reads `folderService.services`, so bindings update once it has started.
    function serviceFor(id) {
      if (!owns(id) || !root.folderService) return null
      return root.folderService.services[root.pluginId]
        ? root.folderService.serviceFor(root.pluginId) : null
    }
    // A clone of a built-in with a service finds its own copy of it here.
    function firstPartyServiceFor(id) { return serviceFor(id) }
    function pluginShellForBarEntry(ownerId, moduleName) { return null }
    function mutateShellConfig(mutator) { return false }

    function forward(method, id, payloadJson) {
      return FolderModel.mayCall(root.identity, method, id) && root.execShell(method, id, payloadJson)
    }
    function summon(id, payloadJson) {
      return owns(id) ? root.callOwn("summon", payloadJson) : forward("summon", id, payloadJson)
    }
    function hide(id) {
      return owns(id) ? root.callOwn("hide") : forward("hide", id)
    }
    function toggle(id, payloadJson) {
      return owns(id) ? root.callOwn("toggle", payloadJson) : forward("toggle", id, payloadJson)
    }
    function isPluginOpen(id) {
      return owns(id) && root.ownOpen()
    }
    function updateEntryInline(id, settings) {
      if (!owns(id)) return false
      var copy = {}
      for (var key in settings) if (key !== "id") copy[key] = settings[key]
      root.settingsPersisted(root.widgetId, copy)
      return true
    }
  }

  // The bar as `shell.bar` shows it to a plugin: a few plain values.
  QtObject {
    id: hostBarState

    readonly property bool barHidden: hostBar.barHidden
    readonly property int barSize: hostBar.barSize
    readonly property string fontFamily: hostBar.fontFamily
    readonly property string position: hostBar.position
    // The bar's thickness on one screen, which a notch can make larger.
    function barSizeFor(screenName) {
      var real = root.realBar && root.realBar.shell ? root.realBar.shell.bar : null
      return real && typeof real.barSizeFor === "function" ? real.barSizeFor(String(screenName || "")) : barSize
    }
  }

  // What the hosted widget sees as `bar`.
  QtObject {
    id: hostBar

    readonly property var shell: hostShell
    readonly property string pluginId: root.widgetId
    readonly property string moduleName: root.widgetId

    readonly property color foreground: root.realBar ? root.realBar.foreground : Commons.Color.foreground
    readonly property color barForeground: root.tileForeground
    readonly property color background: root.realBar ? root.realBar.background : Commons.Color.background
    readonly property color urgent: root.realBar ? root.realBar.urgent : Commons.Color.urgent
    readonly property string fontFamily: root.realBar ? root.realBar.fontFamily : Style.font.family
    readonly property string position: root.realBar ? root.realBar.position : "top"
    readonly property bool vertical: root.realBar ? root.realBar.vertical === true : false
    readonly property bool barHidden: root.realBar ? root.realBar.barHidden === true : false
    readonly property bool sessionLocked: root.realBar ? root.realBar.sessionLocked === true : false
    readonly property int barSize: root.realBar ? root.realBar.barSize : Style.bar.sizeHorizontal
    readonly property bool transparent: root.realBar ? root.realBar.transparent === true : false
    readonly property bool foregroundAnimationEnabled: root.realBar ? root.realBar.foregroundAnimationEnabled !== false : true
    readonly property bool centerSectionRevealHeld: root.realBar ? root.realBar.centerSectionRevealHeld === true : false
    readonly property bool centerHoverRevealSuppressed: root.realBar ? root.realBar.centerHoverRevealSuppressed === true : false
    // The bar's drawer for tray icons has nothing to do with a tray in here.
    readonly property bool traySectionDragActive: false
    readonly property bool traySectionPopoutOpen: false
    readonly property var activePopout: root.realBar ? root.realBar.activePopout : null
    readonly property var foreignPopoutMarker: root.realBar && root.realBar.foreignPopoutMarker ? root.realBar.foreignPopoutMarker : null
    // The real bar's targets, so a click on the bar while a hosted popup is
    // open reaches the folder icon instead of the hidden widget.
    readonly property var clickTargets: root.realBar ? root.realBar.clickTargets : []
    readonly property var layoutConfig: hostShell.barConfig.layout || ({})

    function showTooltip(target, text) { }
    function hideTooltip(target) { }
    function registerClickTarget(target) {
      if (!target || root.targets.indexOf(target) !== -1) return
      var next = root.targets.slice()
      next.push(target)
      root.targets = next
    }
    function unregisterClickTarget(target) {
      root.targets = root.targets.filter(function(item) { return item !== target })
    }
    function requestPopout(owner) { if (root.realBar) root.realBar.requestPopout(owner) }
    function releasePopout(owner) { if (root.realBar) root.realBar.releasePopout(owner) }
    function notePopoutCard(card) {
      if (root.realBar && typeof root.realBar.notePopoutCard === "function") root.realBar.notePopoutCard(card)
    }
    function popoutCardFor(owner) {
      return root.realBar && typeof root.realBar.popoutCardFor === "function" ? root.realBar.popoutCardFor(owner) : null
    }
    function popoutAlignOf(owner) {
      return root.realBar && typeof root.realBar.popoutAlignOf === "function" ? root.realBar.popoutAlignOf(owner) : ""
    }
    function barSizeFor(screenName) { return hostBarState.barSizeFor(screenName) }
    function switchPanelFrom(owner, direction) { return false }
    function targetBelongsToWindow(target, window) {
      return root.realBar ? root.realBar.targetBelongsToWindow(target, window) : false
    }
    // Every copy of the widget, as on the bar: it may leave a scan running,
    // say, that its copy on another monitor still needs.
    function moduleWidgets(id) {
      if (!FolderModel.isSelf(root.identity, id)) return []
      return root.copies().map(function(host) { return host.widget }).filter(function(widget) { return !!widget })
    }
    function run(command) { if (root.realBar) root.realBar.run(command) }
    function setCenterHoverRevealSuppressed(value) {
      if (root.realBar && typeof root.realBar.setCenterHoverRevealSuppressed === "function") root.realBar.setCenterHoverRevealSuppressed(value)
    }
  }

  Loader {
    id: loader
    anchors.fill: parent
    asynchronous: false
    active: !root.builtin && String(root.source) !== ""
    source: root.builtin ? "" : root.source
    onLoaded: {
      injectProps()
      // Twice, as the bar does: root bindings can read `bar` before assignment.
      Qt.callLater(injectProps)
      treeScan.restart()
    }
    onStatusChanged: if (status === Loader.Error) console.warn("Bar Folder: failed to load " + root.widgetId + " from " + root.source)

    function injectProps() {
      var target = loader.item
      if (!target) return
      if ("bar" in target) target.bar = hostBar
      if ("moduleName" in target && !target.moduleName) target.moduleName = root.widgetId
      if ("settings" in target && root.widgetSettings) target.settings = root.widgetSettings
    }
  }

  // As on the bar, a widget hears of its settings when they change. Every
  // change of shell.json, whatever changed, makes new objects of the same.
  property string settingsJson: ""
  onWidgetSettingsChanged: {
    if (!widgetSettings) return
    var json = FolderModel.entryJson(widgetSettings)
    if (json === settingsJson) return
    settingsJson = json
    loader.injectProps()
  }
}
