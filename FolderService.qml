import QtQuick
import QtQml.Models
import Quickshell
import Quickshell.Hyprland
import qs.Commons as Commons
import "lib/FolderModel.js" as FolderModel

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
  // pluginId -> what it sees as `shell`: one object for all its parts.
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
    root.safeDestroy(facade)
  }

  // Hands a service or a panel what the shell injects into a third-party one,
  // in the shell's order.
  function equip(item, id) {
    var facade = root.facades[id] || null
    if ("omarchyPath" in item) item.omarchyPath = root.omarchyPath
    if ("shell" in item) item.shell = facade
    if ("manifest" in item) item.manifest = facade && facade.manifest ? JSON.parse(JSON.stringify(facade.manifest)) : null
    if ("barWidgetRegistry" in item) item.barWidgetRegistry = facade ? facade._widgetCatalog : null
    if ("pluginRegistry" in item) item.pluginRegistry = facade ? facade._ownRegistry : null
  }

  function start(id, url) {
    var component = Qt.createComponent(url, Component.PreferSynchronous)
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

      property Loader loader: Loader {
        id: panelLoader
        source: panelEntry.spec.url
        active: panelEntry.spec.keepLoaded || root.openPanels[panelEntry.spec.pluginId] === true
        asynchronous: true
        onLoaded: root.panelLoaded(panelEntry.spec.pluginId, panelLoader)
        onStatusChanged: {
          if (status !== Loader.Error) return
          console.warn("Bar Folder: the panel of " + panelEntry.spec.pluginId + " failed to load")
          root.callPanel(panelEntry.spec.pluginId, "hide")
        }
        Component.onDestruction: {
          var id = panelEntry.spec.pluginId
          if (root && root.panelLoaders[id] === panelLoader) root.panelLoaders = root.without(root.panelLoaders, id)
        }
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

  // What a hosted service or panel sees as `shell`: scoped to its own plugin,
  // like the shell's own per-plugin API. Its calls for itself stay here, those
  // for other plugins go as far as the shell would let them
  // (FolderModel.mayCall).
  Component {
    id: facadeComponent

    QtObject {
      id: facade
      property string pluginId: ""
      property string widgetId: ""
      property string clonedFrom: ""
      property var manifest: null
      readonly property var identity: ({ id: widgetId, pluginId: pluginId, firstParty: false, clonedFrom: clonedFrom })
      readonly property var appLibrary: null
      readonly property var bar: QtObject {
        readonly property var real: root && root.shell ? root.shell.bar : null
        readonly property bool barHidden: !!real && real.barHidden === true
        readonly property int barSize: real ? real.barSize : 0
        readonly property string fontFamily: real ? real.fontFamily : ""
        readonly property string position: real ? real.position : "top"
        function barSizeFor(screenName) {
          return real && typeof real.barSizeFor === "function" ? real.barSizeFor(String(screenName || "")) : barSize
        }
      }
      readonly property var barConfig: root ? FolderModel.barConfigFor(root.barConfigJson, root.folderId, widgetId, pluginId) : ({})
      readonly property var idleConfig: ({})
      readonly property bool sessionLocked: false

      // The registries the shell injects besides: a view of the plugin itself,
      // and an empty catalogue of widgets, which only a whole bar needs.
      readonly property var _ownRegistry: QtObject {
        readonly property string pluginId: facade.pluginId
        readonly property var manifest: facade.manifest
        readonly property bool enabled: true
        readonly property var installedPlugins: {
          var own = ({})
          if (manifest) own[pluginId] = manifest
          return own
        }
        function isEnabled(id) { return String(id || "") === pluginId }
        function resolveEnabledId(id) { return String(id || "") === pluginId ? pluginId : "" }
        function entryPointUrl(candidate, kind) {
          return candidate && String(candidate.id || "") === pluginId ? FolderModel.entryPointUrl(manifest, kind) : ""
        }
      }
      readonly property var _widgetCatalog: QtObject {
        readonly property var widgets: ({})
        readonly property int revision: 0
        function metadataFor(id) { return null }
        function availableIds() { return [] }
        function has(id) { return false }
      }

      function owns(id) { return FolderModel.isSelf(identity, id) }
      function ownCall(method, payloadJson) { return !!root && root.callOwn(pluginId, method, payloadJson) }
      // A call for another plugin goes to the shell's IPC registry in this
      // process, so its payload never becomes a process argument that other
      // local accounts could read in /proc (see HostedWidget.execShell).
      function shellCall(method, id, payloadJson) {
        if (!FolderModel.mayCall(identity, method, id)) return false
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

      function serviceFor(id) { return owns(id) && root ? root.serviceFor(pluginId) : null }
      function firstPartyServiceFor(id) { return serviceFor(id) }
      function pluginShellForBarEntry(ownerId, moduleName) { return null }
      function summon(id, payloadJson) { return owns(id) ? ownCall("summon", payloadJson) : shellCall("summon", id, payloadJson) }
      function hide(id) { return owns(id) ? ownCall("hide") : shellCall("hide", id) }
      function toggle(id, payloadJson) { return owns(id) ? ownCall("toggle", payloadJson) : shellCall("toggle", id, payloadJson) }
      function isPluginOpen(id) { return owns(id) && !!root && root.ownOpen(pluginId) }
      function updateEntryInline(id, settings) {
        return owns(id) && !!root && root.folders.some(function(folder) { return !!folder && folder.saveHosted(pluginId, settings) })
      }
      function mutateShellConfig(mutator) { return false }
    }
  }
}
