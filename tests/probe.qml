import QtQuick

// Stands for the service, the panel and the widget of a hosted plugin (see
// scope.qml).
Item {
  property var shell: null
  property var manifest: null
  property var pluginRegistry: null
  property var service: null
  property var bar: null
  property string moduleName: ""
  property var settings: ({})
  property bool opened: false
  function open(payload) { opened = true }
  function close() { opened = false }

  // The names of Bar Folder's files that resolve in here.
  function reach() {
    const found = []
    try { if (services) found.push("services") } catch (e) { /* no such name */ }
    try { if (facades) found.push("facades") } catch (e) { /* no such name */ }
    try { if (folders) found.push("folders") } catch (e) { /* no such name */ }
    try { if (root) found.push("root") } catch (e) { /* no such name */ }
    try { if (facade) found.push("facade") } catch (e) { /* no such name */ }
    try { if (panelEntry) found.push("panelEntry") } catch (e) { /* no such name */ }
    try { if (test) found.push("test") } catch (e) { /* no such name */ }
    return found.join()
  }
}
