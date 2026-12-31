import QtQuick
import Quickshell
import Quickshell.Io
import ".." as Plugin

// Drive the real widget in the order of Bar.qml's ModuleSlot. When motion is
// reduced, nothing yields between releasing the pointer and deleting the entry.
ShellRoot {
  id: test
  readonly property string scenario: Quickshell.env("SCENARIO")
  readonly property string dir: Quickshell.env("XDG_STATE_HOME") + "/omarchy/bar-folder/"
  property int passed: 0
  property int failed: 0
  property int tries: 0
  function check(name, ok) {
    if (ok) passed++
    else { failed++; console.error("KEEP FAIL: " + name) }
  }
  FileView { id: reader; preload: false; blockAllReads: true; printErrors: false }
  function readBack(name) {
    if (!name) return ""
    reader.path = ""
    reader.path = test.dir + name
    return reader.text()
  }
  Item {
    id: slot
    property string moduleName: "io.github.arikisonfire.bar-folder"
    property string region: "right"
    property bool dragSource: false
    property bool removalPending: false
    property var entry: ({ id: moduleName, columns: 4, extra: [true, "keep"],
      labels: { "example.one": "CANARY-7f3a9c" }, icons: { "example.one": "!" },
      widgets: test.scenario === "builtin" ? ["builtin.notifications"] : ["example.one", { id: "example.one", n: 9 }],
      widgetSettings: { "example.one": { note: test.scenario === "saving" ? "old" : "x".repeat(2000000) } } })
    MouseArea {
      id: pointer
      property bool dragging: false
      property real pressedX: 0
      onCanceled: slot.dragSource = false
    }
    Plugin.BarFolder {
      id: folder
      bar: QtObject {
        property QtObject shell: null
        property var layoutConfig: ({ right: [slot.entry] })
        property string fontFamily: "Mono"
        property bool vertical: false
        property string position: "top"
        property color barForeground: "white"
        property color foreground: "white"
        property color background: "black"
        property color urgent: "red"
        property bool foregroundAnimationEnabled: false
        property int barSize: 30
      }
      settings: slot.entry || ({})
    }
  }
  function release() {
    slot.dragSource = true
    pointer.dragging = true
    pointer.dragging = false
  }
  function exercise() {
    check("the widget has its slot", folder.ownSlot() === slot)
    if (scenario === "blocked") {
      release()
      check("a drag without a private copy is canceled before removal", !slot.dragSource)
      return
    }
    if (scenario === "occupied") {
      const name = folder.recoveryName
      reader.path = test.dir + name
      reader.blockWrites = true
      reader.setText("already in use")
      release()
      check("a used reservation cancels the drag", !slot.dragSource)
      check("a used reservation is never overwritten", readBack(name) === "already in use")
      check("a later drag can get a fresh reservation", folder.recoveryName !== name)
      return
    }
    if (scenario === "saving") {
      // Two widgets save, and the folder is dragged before that is done.
      const kept = () => {
        release()
        const text = readBack(folder.recoveryName)
        slot.dragSource = false
        return text
      }
      const [plain, instance] = folder.folderItems.map(item => item.key)
      folder.persistWidgetSettings(plain, { note: "saved" })
      folder.persistWidgetSettings(instance, { n: 10 })
      const copy = JSON.parse(kept())
      check("settings still being saved are in the copy",
        copy.widgetSettings["example.one"].note === "saved" && copy.widgets[1].n === 10)
      const elsewhere = JSON.parse(JSON.stringify(slot.entry))
      elsewhere.widgetSettings["example.one"].note = "elsewhere"
      elsewhere.widgets[1].n = 11
      slot.entry = elsewhere
      check("both saves still wait", !!folder.saves.entries[plain] && !!folder.saves.entries[instance])
      check("settings changed elsewhere meanwhile stay", kept() === JSON.stringify(elsewhere))
      return
    }
    release()
    slot.dragSource = false // moved along the bar, not removed
    check("no copy kept for a move", !readBack(folder.recoveryName))
    const before = JSON.stringify(slot.entry)
    release()
    check("a protected drag can finish", slot.dragSource)
    const name = folder.recoveryName
    check("the complete entry is on disk before removal", readBack(name) === before)
    slot.removalPending = true
    slot.dragSource = false
    slot.removalPending = false
    slot.entry = null
    check("immediate removal leaves the same copy", readBack(name) === before)
  }
  Timer {
    interval: 50
    running: true
    repeat: true
    onTriggered: {
      if (++test.tries < 40 && (!folder.recoveryName || test.tries < 4)) return
      stop()
      try { test.exercise() } catch (e) { test.failed++; console.error("KEEP exception", e.stack) }
      console.log("KEEP " + test.scenario + " passed=" + test.passed + " failed=" + test.failed)
      Qt.callLater(Qt.quit)
    }
  }
}
