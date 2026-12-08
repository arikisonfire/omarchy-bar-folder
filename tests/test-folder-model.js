#!/usr/bin/env node
// Tests for lib/FolderModel.js: every widget hosted in the folder must read
// and save only its own entry, however the folder's list changes before the
// folder has caught up with it.
//
// The scenarios follow the folder's own steps. A tile list is resolved, one
// widget is built per tile (FolderModel.hostSpecs), and then the list changes
// under those widgets: a reorder, a tile dragged out, a resolver run that
// ends after the ids changed, a hand-edited entry without an id. Each widget
// then reads its settings and saves new ones. As a check that the scenarios
// can tell, they also run through the positional lookup Bar Folder used
// until 1.2.1 (`legacy` below), which must get them wrong.
//
// A save goes to layout.sh `settings` (tests/test-layout.sh), which changes
// only the tile it names in the current shell.json. So the scenarios check
// what the folder sends: that tile, as stored, with the settings it holds.
// The save queue is checked last: saves run one at a time, a widget that
// saves twice sends its newest settings, and it reads what it saved until
// shell.json shows it.
//
// Usage: node tests/test-folder-model.js
"use strict"

const path = require("path")
const M = require(path.join(__dirname, "..", "lib", "FolderModel.js"))

const SECRET = "CANARY-settings-5b2c"
let pass = 0
let fail = 0
function check(name, got, want) {
  const g = JSON.stringify(got)
  const w = JSON.stringify(want)
  if (g === w) {
    console.log("ok   " + name)
    pass++
  } else {
    console.log("FAIL " + name)
    console.log("       want: " + w)
    console.log("       got:  " + g)
    fail++
  }
}
const clone = (value) => JSON.parse(JSON.stringify(value))

// The resolver's answer for a set of ids, as resolve-widgets.sh gives it.
function answer(set, extra) {
  return JSON.parse(set).map((id) => Object.assign({
    id, pluginId: id, url: "file:///plugins/" + id + "/Widget.qml", name: id, builtin: false, serviceUrl: ""
  }, (extra || {})[id] || {}))
}

// What the folder does when it loads: items, one run, tiles and widgets.
function load(folder) {
  const memo = {}
  const items = M.folderItems(folder.widgets, memo)
  const set = M.idSet(items)
  const resolved = M.finishRun(set, set, answer(set))
  const tiles = M.tiles(items, resolved)
  const hosts = M.hostSpecs(tiles).map((spec) => {
    const [key, id] = JSON.parse(spec)
    return { key, id }
  })
  return { memo, items, set, resolved, tiles, hosts }
}

function hostOf(hosts, id) {
  return hosts.find((host) => host.id === id)
}

// The save the folder sends when the widget under `key` saves `values`.
function saveJob(items, widgetSettings, key, values) {
  return M.nextSave(M.queueSave(M.saveQueue(), key, values), items, widgetSettings).job
}

// The lookup of Bar Folder 1.2.1, BarFolder.qml settingsAt() and
// persistWidgetSettings(): a widget built from the resolver's list reads and
// saves the entry at its position in the folder's current list.
const legacy = {
  items(widgets) {
    return widgets.map((element) => {
      if (element && typeof element === "object") {
        const settings = clone(element)
        const id = String(settings.id || "")
        delete settings.id
        return { id, own: true, settings }
      }
      return { id: String(element), own: false, settings: null }
    })
  },
  settingsAt(folder, index) {
    const item = legacy.items(folder.widgets)[index]
    if (!item) return {}
    if (item.own) return item.settings
    return folder.widgetSettings && folder.widgetSettings[item.id] ? folder.widgetSettings[item.id] : {}
  },
  persist(folder, index, values) {
    const item = legacy.items(folder.widgets)[index]
    if (!item) return null
    const entry = clone(folder)
    if (item.own) {
      entry.widgets[index] = Object.assign({ id: item.id }, values)
    } else {
      entry.widgetSettings = entry.widgetSettings || {}
      entry.widgetSettings[item.id] = values
    }
    return entry
  }
}

const DISPLAY = { scale: 2 }
const STOPWATCH = { mode: "timer", token: SECRET }

console.log("== a reorder before the folder catches up (plain ids)")
{
  const before = { widgets: ["example.display", "example.stopwatch"],
    widgetSettings: { "example.display": DISPLAY, "example.stopwatch": STOPWATCH } }
  const state = load(before)
  const after = Object.assign(clone(before), { widgets: ["example.stopwatch", "example.display"] })
  const items = M.folderItems(after.widgets, state.memo)
  const display = hostOf(state.hosts, "example.display")
  const stopwatch = hostOf(state.hosts, "example.stopwatch")

  check("1.2.1 hands the display widget the stopwatch's settings", legacy.settingsAt(after, 0), STOPWATCH)
  check("1.2.1 saves the display's settings into the stopwatch's entry",
    legacy.persist(after, 0, { scale: 3 }).widgetSettings["example.stopwatch"], { scale: 3 })

  check("the display widget reads its own settings", M.settingsFor(items, after.widgetSettings, display.key), DISPLAY)
  check("the stopwatch widget reads its own settings", M.settingsFor(items, after.widgetSettings, stopwatch.key), STOPWATCH)
  const job = saveJob(items, after.widgetSettings, display.key, { scale: 3 })
  check("a save names the display's tile, at its new place", [job.id, job.from, job.payload.tile], ["example.display", 1, "example.display"])
  check("with the display's settings and nothing else", job.payload, { tile: "example.display", expected: DISPLAY, values: { scale: 3 } })
  check("the ids to resolve are the same, so no resolver run", M.idSet(items), state.set)
  check("and every widget stays", M.hostSpecs(M.tiles(items, state.resolved)), M.hostSpecs(state.tiles))
  check("the tiles take the new order", M.tiles(items, state.resolved).map((tile) => tile.id), ["example.stopwatch", "example.display"])
}

console.log("== two instances of one widget trade places")
{
  const cloud = { id: "example.tray", items: ["cloud"], token: SECRET }
  const before = { widgets: ["example.tray", cloud], widgetSettings: { "example.tray": { items: ["dictation"] } } }
  const state = load(before)
  const after = Object.assign(clone(before), { widgets: [cloud, "example.tray"] })
  const items = M.folderItems(after.widgets, state.memo)
  const [first, second] = state.items

  check("1.2.1 hands the first instance the second one's settings", legacy.settingsAt(after, 0), { items: ["cloud"], token: SECRET })
  check("the first instance keeps its key", M.itemFor(items, first.key).own, false)
  check("and reads its own settings", M.settingsFor(items, after.widgetSettings, first.key), { items: ["dictation"] })
  check("the second instance reads its own", M.settingsFor(items, after.widgetSettings, second.key), { items: ["cloud"], token: SECRET })
  const job = saveJob(items, after.widgetSettings, second.key, { items: ["vault"] })
  check("a save of the second names its own object, at its new place", [job.from, job.payload.tile], [0, cloud])
  check("with its own settings", [job.payload.expected, job.payload.values], [{ items: ["cloud"], token: SECRET }, { items: ["vault"] }])
  const plain = saveJob(items, after.widgetSettings, first.key, { items: ["vpn"] })
  check("a save of the first names the plain id, with widgetSettings[id]", plain.payload, { tile: "example.tray", expected: { items: ["dictation"] }, values: { items: ["vpn"] } })
}

console.log("== settings change and the tiles move (written from elsewhere)")
{
  const before = { widgets: ["example.display", { id: "example.tray", items: ["a"] }, { id: "example.tray", items: ["b"] }] }
  const state = load(before)
  const [display, a, b] = state.items
  const items = M.folderItems([{ id: "example.tray", items: ["b"] }, { id: "example.tray", items: ["a2"] }, "example.display"], state.memo)
  check("an unchanged instance that moved keeps its key", M.itemFor(items, b.key).settings, { items: ["b"] })
  check("a changed instance keeps its key", M.itemFor(items, a.key).settings, { items: ["a2"] })
  check("the plain id keeps its key", M.itemFor(items, display.key).id, "example.display")
  check("no key moves to another widget", items.every((item) => item.key.indexOf(item.id + "#") === 0), true)
}

console.log("== a tile dragged out while its widget still runs")
{
  const before = { widgets: ["example.display", "example.stopwatch"],
    widgetSettings: { "example.display": DISPLAY, "example.stopwatch": STOPWATCH } }
  const state = load(before)
  const after = { widgets: ["example.stopwatch"], widgetSettings: { "example.stopwatch": STOPWATCH } }
  const items = M.folderItems(after.widgets, state.memo)
  const display = hostOf(state.hosts, "example.display")
  const stopwatch = hostOf(state.hosts, "example.stopwatch")

  check("1.2.1 hands the leaving display widget the stopwatch's settings", legacy.settingsAt(after, 0), STOPWATCH)
  check("the leaving widget reads nothing (keeps what it had)", M.settingsFor(items, after.widgetSettings, display.key), null)
  check("and its saves are dropped", saveJob(items, after.widgetSettings, display.key, { scale: 9 }), null)
  check("the stopwatch keeps its key and settings", M.settingsFor(items, after.widgetSettings, stopwatch.key), STOPWATCH)
  check("only the leaving widget goes", M.hostSpecs(M.tiles(items, state.resolved)).map((spec) => JSON.parse(spec)[1]), ["example.stopwatch"])
}

console.log("== a resolver run that ends after the ids changed")
{
  const before = { widgets: ["example.display", "example.stopwatch"],
    widgetSettings: { "example.display": DISPLAY, "example.stopwatch": STOPWATCH } }
  const state = load(before)
  const after = Object.assign(clone(before), { widgets: ["example.clone", "example.display", "example.stopwatch"] })
  after.widgetSettings["example.clone"] = { token: "clone's" }
  const items = M.folderItems(after.widgets, state.memo)
  const current = M.idSet(items)
  const stale = answer(state.set)

  check("1.2.1 builds widgets from the stale answer that read by position",
    stale.map((record, index) => legacy.settingsAt(after, index)), [{ token: "clone's" }, DISPLAY])
  check("the stale answer is dropped", M.finishRun(state.set, current, stale), null)
  const fresh = M.finishRun(current, current, answer(current))
  check("the answer for the current ids is taken", Object.keys(fresh).sort(), ["example.clone", "example.display", "example.stopwatch"])
  const tiles = M.tiles(items, fresh)
  check("each tile gets the record of its own id", tiles.map((tile) => tile.id === tile.pluginId && tile.url.endsWith("/" + tile.id + "/Widget.qml")), [true, true, true])
  check("the widgets already there stay", M.hostSpecs(tiles).filter((spec) => M.hostSpecs(state.tiles).indexOf(spec) !== -1).length, 2)
  const swapped = M.finishRun(current, current, answer(current, { "example.display": { pluginId: "local.display", url: "file:///plugins/local.display/Widget.qml" } }))
  check("a tile that comes to resolve to another plugin gets a new widget",
    M.hostSpecs(M.tiles(items, swapped)).filter((spec) => M.hostSpecs(tiles).indexOf(spec) === -1).map((spec) => JSON.parse(spec).slice(1, 3)),
    [["example.display", "local.display"]])
}

console.log("== entries without an id shift nothing")
{
  const folder = { widgets: ["", "example.display", { items: ["x"] }, "example.stopwatch"],
    widgetSettings: { "example.display": DISPLAY, "example.stopwatch": STOPWATCH } }
  const state = load(folder)
  check("the resolver gets the ids only", state.set, JSON.stringify(["example.display", "example.stopwatch"]))
  check("1.2.1 hands the stopwatch the display's settings", legacy.settingsAt(folder, 1), DISPLAY)
  check("each widget reads its own settings", state.hosts.map((host) => M.settingsFor(state.items, folder.widgetSettings, host.key)), [DISPLAY, STOPWATCH])
  check("tiles only for entries with an id", state.tiles.map((tile) => tile.id), ["example.display", "example.stopwatch"])
}

console.log("== saving: what the folder sends")
{
  const folder = { id: "io.github.arikisonfire.bar-folder", columns: 2, widgets: ["example.display", { id: "example.tray", items: ["a"] }],
    widgetSettings: { "example.display": DISPLAY } }
  const items = M.folderItems(folder.widgets, {})
  const [display, tray] = items
  const job = saveJob(items, folder.widgetSettings, tray.key, { id: "something.else", items: ["b"] })
  check("an instance names its own object, and an id in its settings renames nothing",
    job.payload, { tile: { id: "example.tray", items: ["a"] }, expected: { items: ["a"] }, values: { items: ["b"] } })
  check("the save carries only its tile, never the folder's entry", Object.keys(job.payload).sort(), ["expected", "tile", "values"])
  check("a save from an unknown key sends nothing", saveJob(items, folder.widgetSettings, "example.tray#99", { items: ["c"] }), null)
  check("the saved values are copies", (() => {
    const values = { nested: { n: 1 } }
    const queue = M.queueSave(M.saveQueue(), display.key, values)
    values.nested.n = 2
    return M.nextSave(queue, items, folder.widgetSettings).job.payload.values.nested.n
  })(), 1)
  const none = M.folderItems(["example.display"], {})
  check("a plain id without stored settings starts from none", saveJob(none, {}, none[0].key, { scale: 1 }).payload.expected, {})
}

console.log("== saving: one at a time, the newest settings, read until shell.json shows them")
{
  const tray = (items) => ({ id: "example.tray", items })
  let folder = { widgets: ["example.display", tray(["a"]), "example.stopwatch"],
    widgetSettings: { "example.display": DISPLAY, "example.stopwatch": STOPWATCH } }
  const memo = {}
  let items = M.folderItems(folder.widgets, memo)
  const [display, inst, stopwatch] = items
  let q = M.saveQueue()

  q = M.queueSave(q, display.key, { scale: 3 })
  q = M.queueSave(q, stopwatch.key, { mode: "clock" })
  q = M.queueSave(q, display.key, { scale: 4 })
  check("a widget reads what it saved before it is sent", M.savedSettings(q, display.key), { scale: 4 })
  let step = M.nextSave(q, items, folder.widgetSettings)
  q = step.queue
  check("the oldest tile goes first, with its newest settings only", [step.job.key, step.job.payload.values], [display.key, { scale: 4 }])
  check("nothing else runs meanwhile", M.nextSave(q, items, folder.widgetSettings).job, null)
  q = M.queueSave(q, display.key, { scale: 5 })
  check("it reads its newest settings while its save runs", M.savedSettings(q, display.key), { scale: 5 })
  q = M.finishSave(q, 0, 1000)
  step = M.nextSave(q, items, folder.widgetSettings)
  q = step.queue
  check("then the next tile", [step.job.key, step.job.payload.values], [stopwatch.key, { mode: "clock" }])
  q = M.finishSave(q, 0, 1000)
  step = M.nextSave(q, items, folder.widgetSettings)
  q = step.queue
  check("a tile that saved again starts from its save that landed, though shell.json does not show it yet",
    [step.job.key, step.job.payload.expected, step.job.payload.values], [display.key, { scale: 4 }, { scale: 5 }])
  q = M.finishSave(q, 0, 2000)
  check("nothing waits now", M.nextSave(q, items, folder.widgetSettings).job, null)

  check("both wait for shell.json", M.savesSettling(q), true)
  check("an old shell.json keeps them", M.settleSaves(q, items, folder.widgetSettings, 2500), q)
  folder = { widgets: folder.widgets, widgetSettings: { "example.display": { scale: 5 }, "example.stopwatch": STOPWATCH } }
  items = M.folderItems(folder.widgets, memo)
  q = M.settleSaves(q, items, folder.widgetSettings, 2600)
  check("a tile shell.json shows lets go", M.savedSettings(q, display.key), undefined)
  check("the other still reads its save", M.savedSettings(q, stopwatch.key), { mode: "clock" })
  q = M.settleSaves(q, items, folder.widgetSettings, 1000 + M.SAVE_SETTLE_MS)
  check("after a while it reads shell.json again", [M.savedSettings(q, stopwatch.key), M.savesSettling(q)], [undefined, false])

  {
    let r = M.queueSave(M.saveQueue(), inst.key, { items: ["b"] })
    r = M.finishSave(M.nextSave(r, items, folder.widgetSettings).queue, 0, 3000)
    r = M.queueSave(r, inst.key, { items: ["c"] })
    const again = M.nextSave(r, items, folder.widgetSettings).job
    check("an instance that saves again names itself as its last save left it, before shell.json shows it",
      [again.payload.tile, again.payload.expected, again.payload.values], [tray(["b"]), { items: ["b"] }, { items: ["c"] }])
  }

  q = M.queueSave(q, inst.key, { items: ["b"] })
  check("a dragged instance goes as it will be once its settings have landed",
    [M.movedTile(q, inst), M.movedTile(q, display), M.movedTile(M.saveQueue(), inst)], [tray(["b"]), "example.display", tray(["a"])])
  step = M.nextSave(q, items, folder.widgetSettings)
  q = M.queueSave(step.queue, inst.key, { items: ["c"] })
  q = M.finishSave(q, 75, 3000)
  check("a save left out drops what the widget saved since", [M.savedSettings(q, inst.key), M.nextSave(q, items, folder.widgetSettings).job], [undefined, null])
  q = M.queueSave(q, inst.key, { items: ["d"] })
  q = M.finishSave(M.nextSave(q, items, folder.widgetSettings).queue, 1, 3000)
  check("so does a failed one", M.savedSettings(q, inst.key), undefined)

  q = M.queueSave(q, inst.key, { items: ["e"] })
  const gone = M.folderItems(["example.display", "example.stopwatch"], memo)
  check("a tile that has left drops its queued settings", [M.settleSaves(q, gone, folder.widgetSettings, 4000).entries[inst.key], M.nextSave(q, gone, folder.widgetSettings).job], [undefined, null])
  step = M.nextSave(q, items, folder.widgetSettings)
  q = M.settleSaves(step.queue, gone, folder.widgetSettings, 4000)
  check("one whose save runs keeps it until it ends", M.savedSettings(q, inst.key), { items: ["e"] })
  q = M.settleSaves(M.finishSave(q, 0, 4100), gone, folder.widgetSettings, 4200)
  check("and lets go once it has", M.savedSettings(q, inst.key), undefined)
}

console.log("== keys and lists")
{
  const memo = {}
  const items = M.folderItems(["example.a", "example.a"], memo)
  check("twins get keys of their own", items[0].key !== items[1].key, true)
  check("the same list keeps the same keys", M.folderItems(["example.a", "example.a"], memo).map((item) => item.key), items.map((item) => item.key))
  check("an empty list keeps nothing", M.folderItems([], memo), [])
  check("after it, entries get new keys", M.folderItems(["example.a"], memo)[0].key === items[0].key, false)
  const qmlList = { length: 2, 0: "example.b", 1: { id: "example.c", x: 1 } }
  check("a QML list is read like an array", M.folderItems(qmlList, {}).map((item) => [item.id, item.own]), [["example.b", false], ["example.c", true]])
  check("a string is no list", M.folderItems("example.a", {}), [])
  check("the ids to resolve: sorted, once, without empty ones", M.idSet(M.folderItems(["b", "a", "", "b", { x: 1 }], {})), '["a","b"]')
  check("an id the answer misses fails to load", M.resolution('["a","b"]', [{ id: "a", url: "file:///a" }]).b, { id: "b", pluginId: "b", url: "", name: "b", builtin: false, serviceUrl: "", manifest: null })
  check("an answer that is not a list fails every tile", [M.resolution('["a"]', { a: 1 }).a.url, M.resolution('["a"]', null).a.url], ["", ""])
  check("records of ids not asked for are left out", Object.keys(M.resolution('["a"]', [{ id: "a" }, { id: "z" }])), ["a"])
  check("an id like __proto__ is just an id", Object.keys(M.resolution('["__proto__"]', [])), ["__proto__"])
  const odd = M.folderItems(["constructor"], {})
  check("widgetSettings are read as own fields only", M.settingsFor(odd, {}, odd[0].key), {})
  check("key order does not change an entry", M.entryJson({ b: 1, a: [{ d: 2, c: 3 }] }), M.entryJson({ a: [{ c: 3, d: 2 }], b: 1 }))
}

console.log("passed=" + pass + " failed=" + fail)
process.exit(fail === 0 ? 0 : 1)
