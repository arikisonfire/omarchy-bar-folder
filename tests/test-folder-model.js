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
  const saved = M.persistedEntry(after, items, display.key, { scale: 3 })
  check("a save lands in the display's entry", saved.widgetSettings["example.display"], { scale: 3 })
  check("and leaves the stopwatch's alone", saved.widgetSettings["example.stopwatch"], STOPWATCH)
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
  const saved = M.persistedEntry(after, items, second.key, { items: ["vault"] })
  check("a save of the second lands in its own object, at its new place", saved.widgets, [{ id: "example.tray", items: ["vault"] }, "example.tray"])
  check("and leaves the first one's settings alone", saved.widgetSettings, { "example.tray": { items: ["dictation"] } })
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
  check("and its saves are dropped", M.persistedEntry(after, items, display.key, { scale: 9 }), null)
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

console.log("== saving")
{
  const folder = { id: "io.github.arikisonfire.bar-folder", columns: 2, widgets: ["example.display", { id: "example.tray", items: ["a"] }],
    widgetSettings: { "example.display": DISPLAY } }
  const items = M.folderItems(folder.widgets, {})
  const [display, tray] = items
  const saved = M.persistedEntry(folder, items, tray.key, { id: "something.else", items: ["b"] })
  check("an instance's own object is replaced, its id kept", saved.widgets[1], { id: "example.tray", items: ["b"] })
  check("the folder's own fields stay, its id left out", [saved.columns, "id" in saved], [2, false])
  check("a save that changes nothing is dropped", M.persistedEntry(folder, items, display.key, { scale: 2 }), null)
  const moved = Object.assign(clone(folder), { widgets: [{ id: "example.tray", items: ["a"] }, "example.display"] })
  check("a save against a list that moved on is dropped", M.persistedEntry(moved, items, tray.key, { items: ["c"] }), null)
  check("a save from an unknown key is dropped", M.persistedEntry(folder, items, "example.tray#99", { items: ["c"] }), null)
  check("the saved values are copies", (() => {
    const values = { nested: { n: 1 } }
    const entry = M.persistedEntry(folder, items, display.key, values)
    values.nested.n = 2
    return entry.widgetSettings["example.display"].nested.n
  })(), 1)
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
