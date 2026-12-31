import QtQuick
import Quickshell

// What the parts of a hosted plugin can reach. tests/test-scope.sh puts this
// into a Quickshell config of its own, next to the real FolderService.qml and
// HostedWidget.qml, and starts it there.
ShellRoot {
  id: test
  property int passed: 0
  property int failed: 0
  property string written: ""
  property string opened: ""
  readonly property string own: "example.one"
  readonly property string other: "example.two"
  readonly property string probeUrl: "file://" + Quickshell.shellPath("probe.qml")
  property var host: null
  property var widget: null

  function check(name, ok) {
    if (ok) passed++
    else { failed++; console.error("FAIL: " + name) }
  }
  function trySet(obj, field, value) {
    try { obj[field] = value } catch (e) { /* read-only */ }
  }
  function create(name, properties) {
    const component = Qt.createComponent(Qt.resolvedUrl(name + ".qml"))
    if (component.status !== Component.Ready) throw new Error(component.errorString())
    const obj = component.createObject(null, properties)
    if (!obj) throw new Error("could not create " + name)
    return obj
  }
  function tile(id, clonedFrom, panel) {
    return {
      id: id, pluginId: id, clonedFrom: clonedFrom, serviceUrl: probeUrl, panelUrl: panel ? probeUrl : "",
      keepLoaded: panel, manifest: { id: id, __sourceDir: "/plugins/" + id, entryPoints: { service: "Service.qml" } }
    }
  }
  // What the bar holds: one folder with both tiles, each with a secret.
  readonly property var barConfig: ({ layout: { right: [{
    id: "io.github.arikisonfire.bar-folder", widgets: [own, other],
    widgetSettings: { [own]: { secret: "one" }, [other]: { secret: "two" } }
  }] } })
  function secrets(config) {
    return config.layout.right.slice(1).map(function(entry) { return entry.secret }).join()
  }

  function start() {
    host = create("FolderService", { shell: {
      barConfig: barConfig,
      bar: { barHidden: false, barSize: 30, fontFamily: "Mono", position: "top", barSizeFor: function() { return 31 } }
    } })
    host.folders = [{
      bar: null,
      saveHosted: function(id) { test.written = id; return true },
      hostedOpen: function(id) { return id === test.other },
      callHosted: function(id) { test.opened = id; return true },
      hostsFor: function() { return [] },
      screenName: function() { return "" }
    }]
    host.lastList = [tile(own, "omarchy.audio", true), tile(other, "", false)]
    host.applySync()
    widget = create("HostedWidget", {
      modelData: JSON.stringify({ key: own, id: own, pluginId: own, url: probeUrl }), folderService: host,
      realBar: { layoutConfig: barConfig.layout, shell: { bar: host.shell.bar } },
      barConfigJson: host.barConfigJson
    })
  }

  function exercise() {
    const service = host.serviceFor(own)
    const theirs = host.serviceFor(other)
    const panel = host.panelItem(own)
    check("both services and the panel run", service && theirs && panel)
    const api = service.shell
    check("service and panel share their own API", api && panel.shell === api)
    check("each plugin has an API of its own", theirs.shell && theirs.shell !== api)
    check("own service and alias", api.serviceFor(own) === service && api.serviceFor("omarchy.audio") === service)
    check("other service denied", !api.serviceFor(other) && !api.firstPartyServiceFor(other))
    check("own settings only", secrets(api.barConfig) === "one")
    check("the folder itself gives no settings away", !api.barConfig.layout.right[0].widgetSettings)
    check("the bar's state", api.bar.barSize === 30 && api.bar.barSizeFor("x") === 31 && api.bar.position === "top")

    // Whatever a part writes to what it was given, it stays who it is.
    const given = [api, api.identity, api.bar, service.pluginRegistry, service.manifest, api.manifest,
      service.pluginRegistry.manifest, service.pluginRegistry.installedPlugins[own]]
    for (const object of given) {
      if (!object) continue
      for (const field of ["pluginId", "widgetId", "clonedFrom", "id", "firstParty", "identity"]) trySet(object, field, other)
      trySet(object, "firstParty", true)
      trySet(object, "__sourceDir", "/plugins/" + other)
    }
    check("the identity cannot be written", api.pluginId === own)
    check("the registry keeps its owner", panel.pluginRegistry.isEnabled(own) && !panel.pluginRegistry.isEnabled(other))
    check("the registry keeps the manifest",
      panel.pluginRegistry.entryPointUrl({ id: own }, "service") === "file:///plugins/" + own + "/Service.qml")
    check("the host keeps the manifest", host.lastList[0].manifest.id === own && host.wanted[own].manifest.id === own)
    check("another service stays private", !api.serviceFor(other) && !api.firstPartyServiceFor(other))
    check("the settings of another tile stay private", secrets(api.barConfig) === "one")
    check("the settings of another tile cannot be written", !api.updateEntryInline(other, {}) && written === "")
    check("another panel cannot be asked about", !api.isPluginOpen(other))
    check("another panel cannot be called", !api.toggle(other) && !api.summon(other) && !api.hide(other) && opened === "")
    check("the bar's own state is not handed out", !api.bar.real)
    check("own service still there", api.serviceFor(own) === service)
    check("own settings still saved", api.updateEntryInline(own, {}) && written === own)
    check("own panel still called", api.hide(own) && !host.openPanels[own] && api.summon(own, "{}") && api.isPluginOpen(own))

    // Names a part does not define itself lead nowhere.
    check("a service sees no names of the folder", service.reach() === "")
    check("a panel sees no names of the folder", panel.reach() === "")

    // A widget is a child of its tile, but what it is given holds as well.
    const bar = widget.widget ? widget.widget.bar : null
    check("the widget has its bar", bar && bar.shell)
    for (const object of [bar, bar.shell, bar.shell.bar])
      for (const field of ["pluginId", "moduleName", "identity"]) trySet(object, field, other)
    check("a widget reaches its own service only", bar.shell.serviceFor(own) === service && !bar.shell.serviceFor(other))
    check("a widget sees its own settings only", secrets(bar.shell.barConfig) === "one")
    check("neither bar view exposes the other tiles", !bar.layoutConfig.right[0].widgetSettings && !bar.shell.barConfig.layout.right[0].widgetSettings)
    check("no shared bar object in the widget API", !bar.shell.bar.real)
    let saved = ""
    widget.settingsPersisted.connect(function(id) { saved += id })
    check("a widget saves its own settings only",
      !bar.shell.updateEntryInline(other, {}) && saved === "" && bar.shell.updateEntryInline(own, {}) && saved === own)
    const owner = widget.widget.parent.parent
    check("the probe reached its own tile", owner === widget)
    const replacement = JSON.stringify({ key: other, id: other, pluginId: other, url: probeUrl, firstParty: true })
    trySet(owner, "modelData", replacement)
    for (const field of ["widgetId", "pluginId", "widgetKey", "clonedFrom"]) trySet(owner, field, other)
    trySet(owner, "firstParty", true)
    trySet(owner.identity, "pluginId", other)
    trySet(owner, "folderId", other)
    check("the widget's view stays filtered", !bar.layoutConfig.right[0].widgetSettings && secrets(bar.shell.barConfig) === "one")
    check("the original widget keeps its identity and key", owner.widgetKey === own && !owner.firstParty && !bar.shell.owns(other))
    check("the widget's service stays bound", !bar.shell.serviceFor(other) && bar.shell.serviceFor(own) === service)
    saved = ""
    check("the widget's saves stay bound", !bar.shell.updateEntryInline(other, {}) && bar.shell.updateEntryInline(own, {}) && saved === own)

    // Out of the folder: what still runs until it is deleted has no say.
    written = ""
    host.lastList = [tile(other, "", false)]
    host.applySync()
    check("the API of a plugin that left does nothing", !api.serviceFor(own) && !api.updateEntryInline(own, {})
      && !api.summon(own) && written === "")
    check("the others stay", host.serviceFor(other) === theirs && theirs.shell.serviceFor(other) === theirs)
    left = [service, panel, api]
    staying = [theirs, theirs.shell]
  }
  // What the event loop has deleted leaves a wrapper without destroy().
  function deleted(object) { return !object || typeof object.destroy !== "function" }
  property var left: []
  property var staying: []

  // The panel and the widget load in the background, and what is deleted goes
  // when the event loop gets to it.
  property int step: 0
  property int tries: 0
  readonly property var steps: [
    function() { exercise() },
    function() {
      check("what left the folder is deleted", left.length === 3 && left.every(deleted))
      check("what stays is not", staying.length === 2 && !staying.some(deleted))
      widget.destroy()
      host.destroy()
    },
    function() { check("nothing outlives the service", staying.length === 2 && staying.every(deleted)) }
  ]
  Timer {
    interval: 50
    repeat: true
    running: true
    onTriggered: {
      const loaded = !!test.host && !!test.host.panelItem && !!test.host.panelItem(test.own) && !!test.widget && !!test.widget.widget
      if (test.step === 0 && !loaded && test.host && test.tries++ < 100) return
      interval = 300
      try { test.steps[test.step]() } catch (e) { test.failed++; console.error(e, e.stack) }
      if (++test.step < test.steps.length) return
      running = false
      console.log("SCOPE passed=" + test.passed + " failed=" + test.failed)
      Qt.callLater(Qt.quit)
    }
  }
  Component.onCompleted: {
    try { start() } catch (e) { failed++; console.error(e, e.stack) }
  }
}
