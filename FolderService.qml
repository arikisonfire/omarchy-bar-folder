import QtQuick
import QtQml.Models
import Quickshell
import Quickshell.Hyprland
import qs.Commons as Commons
import "lib/FolderModel.js" as FolderModel
import "lib/Apart.js" as Apart

// Runs what the plugins inside the folder have besides their widget.
//
// The shell starts a third-party plugin's service, and loads its own panel or
// overlay, only while that plugin is in the bar layout (or in `plugins`), and
// it never hands one plugin another plugin's service. A plugin moved into the
// folder would therefore lose both. This service, created once by the shell
// however many bars there are, runs them the way the shell does, each for its
// own plugin only. resolve-widgets.sh names just the parts the shell does not
// run itself.
Item {
  id: root

  property var shell: null
  property string omarchyPath: ""
  readonly property string folderId: "io.github.arikisonfire.bar-folder"

  // The latest resolved widget list from the Bar Folder widgets.
  property var lastList: []
  // pluginId -> what runs here for it (FolderModel.hostedPlugins), from the
  // latest sync.
  property var wanted: ({})
  // pluginId -> who it is, and in `api` what it sees as `shell`: one object for
  // all its parts.
  property var facades: ({})
  // pluginId -> { url, instance }. Reassigned on every change so the hosted
  // widgets' `serviceFor` bindings re-evaluate.
  property var services: ({})
  property bool shuttingDown: false

  function without(map, key) {
    var next = ({})
    for (var name in map) if (name !== key) next[name] = map[name]
    return next
  }

  function withEntry(map, key, value) {
    var next = root.without(map, key)
    next[key] = value
    return next
  }

  function serviceFor(pluginId) {
    var entry = root.services[String(pluginId || "")]
    return entry ? entry.instance : null
  }

  // The Bar Folder widgets, one per bar. A plugin's service reaches the widget
  // of that plugin through them, and a widget its copies on other monitors.
  property var folders: []

  function attach(folder) {
    if (folder && root.folders.indexOf(folder) === -1) root.folders = root.folders.concat([folder])
  }
  function detach(folder) {
    root.folders = root.folders.filter(function(item) { return !!item && item !== folder })
  }

  // The folder that a call without a mouse means (a hotkey, a plugin's
  // service), by the rule the shell has for its own panels: the one that shows
  // what the call is about, else the one on the monitor with the focus.
  function folderFor(shows) {
    var monitor = Hyprland.focusedMonitor
    var rows = root.folders.map(function(folder) {
      return folder ? { screen: folder.screenName(), open: shows(folder) === true } : null
    })
    var at = FolderModel.pickCopy(rows, monitor ? monitor.name : "")
    return at < 0 ? null : root.folders[at]
  }

  // Every hosted copy of a widget: one per bar, more when the folder holds
  // several of it.
  function hostsOf(widgetId) {
    var found = []
    root.folders.forEach(function(folder) { if (folder) found = found.concat(folder.hostsFor(widgetId)) })
    return found
  }

  // Called by every Bar Folder instance with its resolved widget list, once
  // it knows it. The last list wins after a short pause, so bars that update
  // one after another do not start and stop the same service.
  function sync(list) {
    root.lastList = list || []
    syncDelay.restart()
  }

  // The layout the bars show, by the first folder that has one. A plugin that
  // sits in it itself, after `omarchy bar put` say, is the shell's to run.
  readonly property var layout: {
    for (var i = 0; i < root.folders.length; i++) {
      var folder = root.folders[i]
      if (folder && folder.bar && folder.bar.layoutConfig) return folder.bar.layoutConfig
    }
    return null
  }
  // The shell's view of the bar for this plugin. The hosted ones get its values
  // only, not the object, which they would share.
  readonly property var barState: root.shell ? root.shell.bar : null
  readonly property string barConfigJson: FolderModel.barConfigJson(root.shell ? root.shell.barConfig : null, root.layout)
  onBarConfigJsonChanged: syncDelay.restart()

  // What is gone goes first, a panel before the service it reads from. What is
  // new comes the other way round.
  function applySync() {
    if (root.shuttingDown) return
    var wanted = FolderModel.hostedPlugins(root.lastList, root.layout)
    var specs = FolderModel.panelSpecs(wanted)
    root.wanted = wanted
    root.panelSpecs = root.panelSpecs.filter(function(spec) { return specs.indexOf(spec) !== -1 })
    for (var open in root.openPanels) if (!root.hasPanel(open)) root.forgetPanel(open)
    for (var existing in root.services)
      if (!wanted[existing] || wanted[existing].serviceUrl !== root.services[existing].url) root.stop(existing)
    for (var known in root.facades) if (!wanted[known]) root.dropFacade(known)

    for (var id in wanted) {
      root.prepareFacade(id, wanted[id])
      if (!wanted[id].serviceUrl || root.services[id]) continue
      try {
        root.start(id, wanted[id].serviceUrl)
      } catch (e) {
        console.warn("Bar Folder: could not start the service of " + id + ": " + e)
      }
    }
    root.panelSpecs = specs
  }

  function prepareFacade(id, plugin) {
    var facade = root.facades[id]
    if (!facade) {
      facade = facadeComponent.createObject(null, { pluginId: id })
      if (!facade) return
      root.facades = root.withEntry(root.facades, id, facade)
    }
    facade.widgetId = plugin.id
    facade.clonedFrom = plugin.clonedFrom
    facade.manifest = plugin.manifest
  }

  function dropFacade(id) {
    var facade = root.facades[id]
    root.facades = root.without(root.facades, id)
    if (facade) facade.active = false
    root.safeDestroy(facade)
  }

  // Hands a service or a panel what the shell injects into a third-party one,
  // in the shell's order.
  function equip(item, id) {
    var facade = root.facades[id] || null
    if ("omarchyPath" in item) item.omarchyPath = root.omarchyPath
    if ("shell" in item) item.shell = facade ? facade.api : null
    if ("manifest" in item) item.manifest = facade ? FolderModel.copy(facade.manifest) : null
    if ("barWidgetRegistry" in item) item.barWidgetRegistry = facade ? facade.widgetCatalog : null
    if ("pluginRegistry" in item) item.pluginRegistry = facade ? facade.registry : null
  }

  function start(id, url) {
    var component = Apart.component(url, Component.PreferSynchronous)
    function finalize() {
      if (component.status === Component.Loading) return
      // Skip when the plugin left the folder while its component was loading.
      if (root.shuttingDown || root.services[id]) return
      if (!root.wanted[id] || root.wanted[id].serviceUrl !== url) return
      if (component.status !== Component.Ready) {
        console.warn("Bar Folder: service failed to load for " + id + ": " + component.errorString())
        return
      }
      // No visual parent, as the shell does for third-party services: object
      // traversal from the hosted service must not reach this folder.
      var instance = component.createObject(null)
      if (!instance) {
        console.warn("Bar Folder: could not create the service of " + id)
        return
      }
      try {
        root.equip(instance, id)
      } catch (e) {
        console.warn("Bar Folder: could not set up the service of " + id + ": " + e)
      }
      root.services = root.withEntry(root.services, id, { url: url, instance: instance })
      var panel = root.panelItem(id)
      if (panel && "service" in panel) panel.service = instance
    }
    if (component.status === Component.Loading) component.statusChanged.connect(finalize)
    else finalize()
  }

  // Parentless services can already be gone at teardown, leaving a wrapper without destroy().
  function safeDestroy(o) {
    if (o && typeof o.destroy === "function") o.destroy()
  }

  function stop(id) {
    var entry = root.services[id]
    root.services = root.without(root.services, id)
    if (entry) root.safeDestroy(entry.instance)
  }

  // ---- panels and overlays ----------------------------------------------------
  // As in the shell: one that is `keepLoaded` stays loaded, any other lives
  // from `summon` to `hide`. `open(payload)` waits for it to have loaded.

  // What each of them is loaded from (FolderModel.panelSpecs).
  property var panelSpecs: []
  // pluginId -> true while its panel is open, -> its Loader, and -> the
  // payloads it has not got yet.
  property var openPanels: ({})
  property var panelLoaders: ({})
  property var payloads: ({})
  // Panels whose close() runs right now. Many of them ask their shell to hide
  // them from there.
  property var closing: ({})
  // pluginId -> the entry below whose Loader could not be made or failed for
  // good: its panel opens no more until the plugin gets a new one.
  property var brokenPanels: ({})

  function hasPanel(id) {
    return !!root.wanted[id] && root.wanted[id].panelUrl !== ""
  }

  function panelItem(id) {
    var loader = root.panelLoaders[id]
    return loader ? loader.item : null
  }

  function panelOpen(id) {
    var item = root.panelItem(id)
    if (item && item.opened !== undefined) return item.opened === true
    return root.openPanels[id] === true
  }

  function forgetPanel(id) {
    root.openPanels = root.without(root.openPanels, id)
    root.payloads = root.without(root.payloads, id)
  }

  function deliver(id) {
    var item = root.panelItem(id)
    var waiting = root.payloads[id]
    if (!item || !waiting) return
    root.payloads = root.without(root.payloads, id)
    if (typeof item.open !== "function") return
    waiting.forEach(function(payload) {
      try {
        item.open(payload)
      } catch (e) {
        console.warn("Bar Folder: the panel of " + id + " did not open: " + e)
      }
    })
  }

  // `summon`, `hide` or `toggle` for the panel of a plugin.
  function callPanel(id, method, payload) {
    if (!root.hasPanel(id)) return false
    var action = method === "toggle" ? (root.panelOpen(id) ? "hide" : "summon") : method
    if (action === "summon") {
      if (root.brokenPanels[id]) return false
      root.openPanels = root.withEntry(root.openPanels, id, true)
      root.payloads = root.withEntry(root.payloads, id, (root.payloads[id] || []).concat([String(payload || "")]))
      root.deliver(id)
      return true
    }
    if (action !== "hide") return false
    if (root.closing[id]) return true
    root.closing[id] = true
    var item = root.panelItem(id)
    try {
      if (item && typeof item.close === "function") item.close()
    } catch (e) {
      console.warn("Bar Folder: the panel of " + id + " did not close: " + e)
    }
    delete root.closing[id]
    root.forgetPanel(id)
    return true
  }

  function panelLoaded(id, loader) {
    var item = loader.item
    if (!item) return
    try {
      root.equip(item, id)
      if ("service" in item) item.service = root.serviceFor(id)
    } catch (e) {
      console.warn("Bar Folder: could not set up the panel of " + id + ": " + e)
    }
    root.panelLoaders = root.withEntry(root.panelLoaders, id, loader)
    root.deliver(id)
  }

  Instantiator {
    model: ScriptModel { values: root.panelSpecs }

    delegate: QtObject {
      id: panelEntry
      required property string modelData
      readonly property var spec: JSON.parse(modelData)
      readonly property bool wanted: spec.keepLoaded || root.openPanels[spec.pluginId] === true
      property Loader loader: null

      // Nothing will open what waits for this panel. The next `summon` loads it
      // once more, unless it stays loaded or has no Loader at all.
      function giveUp() {
        var id = panelEntry.spec.pluginId
        if (panelEntry.spec.keepLoaded || !panelEntry.loader) root.brokenPanels[id] = panelEntry
        root.forgetPanel(id)
      }

      // The loader comes from a file of its own, set apart like the services:
      // what it loads sees every name of the file the loader is written in.
      Component.onCompleted: {
        var id = panelEntry.spec.pluginId
        var component = Apart.component(Qt.resolvedUrl("PanelLoader.qml"), Component.PreferSynchronous)
        var made = component.status === Component.Ready ? component.createObject(null) : null
        if (!made) {
          console.warn("Bar Folder: could not make a loader for the panel of " + id + ": " + component.errorString())
          panelEntry.giveUp()
          return
        }
        delete root.brokenPanels[id]
        panelEntry.loader = made
        made.loaded.connect(function() { root.panelLoaded(id, made) })
        made.statusChanged.connect(function() {
          if (made.status !== Loader.Error) return
          console.warn("Bar Folder: the panel of " + id + " failed to load")
          // Later, since a missing file fails while `wanted` is still changing.
          Qt.callLater(panelEntry.giveUp)
        })
        made.active = Qt.binding(function() { return panelEntry.wanted })
        made.source = panelEntry.spec.url
      }
      // It has no parent either, so it goes with its entry here.
      Component.onDestruction: {
        var id = panelEntry.spec.pluginId
        var made = panelEntry.loader
        if (root && root.panelLoaders[id] === made) root.panelLoaders = root.without(root.panelLoaders, id)
        if (root && root.brokenPanels[id] === panelEntry) delete root.brokenPanels[id]
        if (!made || typeof made.destroy !== "function") return
        made.active = false
        made.destroy()
      }
    }
  }

  // ---- calls of a plugin for itself -------------------------------------------
  // They go to its own panel when it has one here, else to its widget.

  function callOwn(pluginId, method, payload) {
    if (root.hasPanel(pluginId)) return root.callPanel(pluginId, method, payload)
    var folder = root.folderFor(function(folder) { return folder.hostedOpen(pluginId) })
    return !!folder && folder.callHosted(pluginId, method)
  }

  function ownOpen(pluginId) {
    if (root.hasPanel(pluginId)) return root.panelOpen(pluginId)
    return root.folders.some(function(folder) { return !!folder && folder.hostedOpen(pluginId) })
  }

  Timer {
    id: syncDelay
    interval: 250
    onTriggered: root.applySync()
  }

  // Hosted services and their facades have no parent, so they do not die with
  // this item on their own.
  Component.onDestruction: {
    root.shuttingDown = true
    for (var id in root.services) if (root.services[id]) root.safeDestroy(root.services[id].instance)
    for (var known in root.facades) root.safeDestroy(root.facades[known])
  }

  // Who a hosted plugin is, and what its service and panel are given: `api` as
  // their `shell`, scoped to their own plugin like the shell's own per-plugin
  // API, and the two registries. These three name the object around them by its
  // id, which no property of theirs leads to. So a plugin can neither reach nor
  // change what every check and every action here goes by. Its calls for itself
  // stay here, those for other plugins go as far as the shell would let them
  // (FolderModel.mayCall).
  Component {
    id: facadeComponent

    QtObject {
      id: facade
      property string pluginId: ""
      property string widgetId: ""
      property string clonedFrom: ""
      property var manifest: null
      // Off once the plugin has left the folder. Its parts still run then,
      // until they are deleted.
      property bool active: true
      readonly property var identity: ({ id: widgetId, pluginId: pluginId, firstParty: false, clonedFrom: clonedFrom })

      function owns(id) { return active && FolderModel.isSelf(identity, id) }
      function ownCall(method, payloadJson) { return !!root && root.callOwn(pluginId, method, payloadJson) }
      // A call for another plugin goes to the shell's IPC registry in this
      // process, so its payload never becomes a process argument that other
      // local accounts could read in /proc (see HostedWidget.execShell).
      function shellCall(method, id, payloadJson) {
        if (!active || !FolderModel.mayCall(identity, method, id)) return false
        var target = String(id || "")
        var args = [target]
        if (method !== "hide") args.push(payloadJson === undefined || payloadJson === null || payloadJson === "" ? "{}" : String(payloadJson))
        try {
          var result = Commons.IpcRegistry.call("shell", method, args)
          if (result && result.ran) return method === "summon" ? result.output === "ok" : true
        } catch (e) {
        }
        Quickshell.execDetached(["omarchy-shell", "-q", "shell", method, target])
        return true
      }

      readonly property var api: QtObject {
        readonly property string pluginId: facade.pluginId
        readonly property var manifest: FolderModel.copy(facade.manifest)
        readonly property var appLibrary: null
        readonly property var bar: QtObject {
          readonly property bool barHidden: !!root && !!root.barState && root.barState.barHidden === true
          readonly property int barSize: root && root.barState ? root.barState.barSize : 0
          readonly property string fontFamily: root && root.barState ? root.barState.fontFamily : ""
          readonly property string position: root && root.barState ? root.barState.position : "top"
          function barSizeFor(screenName) {
            return root && root.barState && typeof root.barState.barSizeFor === "function"
              ? root.barState.barSizeFor(String(screenName || "")) : barSize
          }
        }
        readonly property var barConfig: root ? FolderModel.barConfigFor(root.barConfigJson, root.folderId, facade.widgetId, facade.pluginId) : ({})
        readonly property var idleConfig: ({})
        readonly property bool sessionLocked: false

        function serviceFor(id) { return facade.owns(id) && root ? root.serviceFor(facade.pluginId) : null }
        function firstPartyServiceFor(id) { return serviceFor(id) }
        function pluginShellForBarEntry(ownerId, moduleName) { return null }
        function summon(id, payloadJson) { return facade.owns(id) ? facade.ownCall("summon", payloadJson) : facade.shellCall("summon", id, payloadJson) }
        function hide(id) { return facade.owns(id) ? facade.ownCall("hide") : facade.shellCall("hide", id) }
        function toggle(id, payloadJson) { return facade.owns(id) ? facade.ownCall("toggle", payloadJson) : facade.shellCall("toggle", id, payloadJson) }
        function isPluginOpen(id) { return facade.owns(id) && !!root && root.ownOpen(facade.pluginId) }
        function updateEntryInline(id, settings) {
          return facade.owns(id) && !!root && root.folders.some(function(folder) { return !!folder && folder.saveHosted(facade.pluginId, settings) })
        }
        function mutateShellConfig(mutator) { return false }
      }

      // The registries the shell injects besides: a view of the plugin itself,
      // and an empty catalogue of widgets, which only a whole bar needs.
      readonly property var registry: QtObject {
        readonly property string pluginId: facade.pluginId
        readonly property var manifest: FolderModel.copy(facade.manifest)
        readonly property bool enabled: true
        readonly property var installedPlugins: {
          var own = ({})
          if (manifest) own[pluginId] = manifest
          return own
        }
        function isEnabled(id) { return String(id || "") === pluginId }
        function resolveEnabledId(id) { return String(id || "") === pluginId ? pluginId : "" }
        function entryPointUrl(candidate, kind) {
          return candidate && String(candidate.id || "") === pluginId ? FolderModel.entryPointUrl(facade.manifest, kind) : ""
        }
      }
      readonly property var widgetCatalog: QtObject {
        readonly property var widgets: ({})
        readonly property int revision: 0
        function metadataFor(id) { return null }
        function availableIds() { return [] }
        function has(id) { return false }
      }
    }
  }
}
