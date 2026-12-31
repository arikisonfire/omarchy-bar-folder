import QtQuick
import Quickshell

// A panel that cannot be loaded must not look open, nor collect what nobody
// will ever open. tests/test-scope.sh runs this next to the real
// FolderService.qml: with a PanelLoader.qml that does not compile
// (SCENARIO=loader), and with panels whose own file is missing (SCENARIO=file).
ShellRoot {
  id: test
  readonly property string scenario: Quickshell.env("SCENARIO")
  readonly property string kept: "example.kept"
  readonly property string once: "example.once"
  readonly property string probeUrl: "file://" + Quickshell.shellPath("probe.qml")
  readonly property string missingUrl: "file://" + Quickshell.shellPath("missing.qml")
  property int passed: 0
  property int failed: 0
  property var host: null

  function check(name, ok) {
    if (ok) passed++
    else { failed++; console.error("FAIL: " + scenario + ": " + name) }
  }
  function tile(id, panelUrl, keepLoaded) {
    return {
      id: id, pluginId: id, clonedFrom: "", serviceUrl: probeUrl, panelUrl: panelUrl, keepLoaded: keepLoaded,
      manifest: { id: id, __sourceDir: "/plugins/" + id, entryPoints: { service: "Service.qml" } }
    }
  }
  function show(tiles) {
    host.lastList = tiles
    host.applySync()
  }
  // Nothing is open, and nothing waits to be.
  function idle(id) {
    return !host.panelOpen(id) && host.openPanels[id] === undefined && host.payloads[id] === undefined
  }
  function refuses(id) {
    const api = host.facades[id].api
    return !host.callPanel(id, "summon", "{}") && !host.callPanel(id, "toggle", "{}")
      && !api.summon(id, "{}") && !api.toggle(id, "{}") && !api.isPluginOpen(id) && idle(id)
  }

  function start() {
    const component = Qt.createComponent(Qt.resolvedUrl("FolderService.qml"))
    if (component.status !== Component.Ready) throw new Error(component.errorString())
    host = component.createObject(null, { shell: { barConfig: { layout: {} }, bar: null } })
    // A service may open its panel as it starts, before that has a loader.
    host.openPanels = { [kept]: true }
    host.payloads = { [kept]: ["early"] }
    show([tile(kept, scenario === "loader" ? probeUrl : missingUrl, true), tile(once, missingUrl, false)])
  }

  // The loaders work in the background, so each step waits for the one before.
  property int step: 0
  readonly property var steps: scenario === "loader" ? [
    function() {
      check("what waited for the panel is dropped", idle(kept))
      check("it does not open", refuses(kept) && refuses(once))
      check("closing it still works", host.callPanel(kept, "hide") && idle(kept))
      check("the service runs all the same", !!host.serviceFor(kept) && !!host.serviceFor(once))
      show([])
    },
    function() { show([tile(kept, probeUrl, true)]) },
    function() { check("it does not open either once it is back", refuses(kept)) }
  ] : [
    function() {
      check("what waited for the panel is dropped", idle(kept))
      check("a panel that stays loaded does not open", refuses(kept))
      check("any other is loaded once more", host.callPanel(once, "summon", "{}"))
    },
    function() {
      check("and closed when that fails", idle(once))
      check("each time", host.callPanel(once, "summon", "{}"))
    },
    function() {
      check("it is closed again", idle(once))
      show([tile(kept, probeUrl, true), tile(once, probeUrl, false)])
    },
    function() {
      check("a new loader opens it", host.callPanel(kept, "summon", "{}") && host.panelOpen(kept) && !host.payloads[kept])
      check("the other as well", host.callPanel(once, "summon", "{}"))
    },
    function() { check("once it has loaded", host.panelOpen(once) && !host.payloads[once]) }
  ]
  Timer {
    interval: 400
    repeat: true
    running: true
    onTriggered: {
      try { test.steps[test.step]() } catch (e) { test.failed++; console.error(e, e.stack) }
      if (++test.step < test.steps.length) return
      running = false
      console.log("PANELS " + test.scenario + " passed=" + test.passed + " failed=" + test.failed)
      Qt.callLater(Qt.quit)
    }
  }
  Component.onCompleted: {
    try { start() } catch (e) { failed++; console.error(e, e.stack) }
  }
}
