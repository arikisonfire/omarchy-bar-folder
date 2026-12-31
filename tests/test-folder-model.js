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
    const { key, id } = JSON.parse(spec)
    return { key, id }
  })
  return { memo, items, set, resolved, tiles, hosts }
}

function hostOf(hosts, id) {
  return hosts.find((host) => host.id === id)
}

// The widget under `key` saves `values`, as BarFolder.persistWidgetSettings()
// takes it: with the settings the folder reads for its tile.
function queueSave(queue, items, widgetSettings, key, values) {
  return M.queueSave(queue, key, values, M.settingsFor(items, widgetSettings, key))
}

// The save the folder sends when the widget under `key` saves `values`.
function saveJob(items, widgetSettings, key, values) {
  return M.nextSave(queueSave(M.saveQueue(), items, widgetSettings, key, values), items).job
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
  check("only the leaving widget goes", M.hostSpecs(M.tiles(items, state.resolved)).map((spec) => JSON.parse(spec).id), ["example.stopwatch"])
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
    M.hostSpecs(M.tiles(items, swapped)).filter((spec) => M.hostSpecs(tiles).indexOf(spec) === -1).map((spec) => [JSON.parse(spec).id, JSON.parse(spec).pluginId]),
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
    const queue = queueSave(M.saveQueue(), items, folder.widgetSettings, display.key, values)
    values.nested.n = 2
    return M.nextSave(queue, items).job.payload.values.nested.n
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

  q = queueSave(q, items, folder.widgetSettings, display.key, { scale: 3 })
  q = queueSave(q, items, folder.widgetSettings, stopwatch.key, { mode: "clock" })
  q = queueSave(q, items, folder.widgetSettings, display.key, { scale: 4 })
  check("a widget reads what it saved before it is sent", M.savedSettings(q, display.key), { scale: 4 })
  let step = M.nextSave(q, items)
  q = step.queue
  check("the oldest tile goes first, with its newest settings only", [step.job.key, step.job.payload.values], [display.key, { scale: 4 }])
  check("nothing else runs meanwhile", M.nextSave(q, items).job, null)
  q = queueSave(q, items, folder.widgetSettings, display.key, { scale: 5 })
  check("it reads its newest settings while its save runs", M.savedSettings(q, display.key), { scale: 5 })
  q = M.finishSave(q, 0, 1000)
  step = M.nextSave(q, items)
  q = step.queue
  check("then the next tile", [step.job.key, step.job.payload.values], [stopwatch.key, { mode: "clock" }])
  q = M.finishSave(q, 0, 1000)
  step = M.nextSave(q, items)
  q = step.queue
  check("a tile that saved again starts from its save that landed, though shell.json does not show it yet",
    [step.job.key, step.job.payload.expected, step.job.payload.values], [display.key, { scale: 4 }, { scale: 5 }])
  q = M.finishSave(q, 0, 2000)
  check("nothing waits now", M.nextSave(q, items).job, null)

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
    let r = queueSave(M.saveQueue(), items, folder.widgetSettings, inst.key, { items: ["b"] })
    r = M.finishSave(M.nextSave(r, items).queue, 0, 3000)
    r = queueSave(r, items, folder.widgetSettings, inst.key, { items: ["c"] })
    const again = M.nextSave(r, items).job
    check("an instance that saves again names itself as its last save left it, before shell.json shows it",
      [again.payload.tile, again.payload.expected, again.payload.values], [tray(["b"]), { items: ["b"] }, { items: ["c"] }])
  }

  q = queueSave(q, items, folder.widgetSettings, inst.key, { items: ["b"] })
  check("a dragged instance goes as it will be once its settings have landed",
    [M.movedTile(q, inst), M.movedTile(q, display), M.movedTile(M.saveQueue(), inst)], [tray(["b"]), "example.display", tray(["a"])])
  step = M.nextSave(q, items)
  q = queueSave(step.queue, items, folder.widgetSettings, inst.key, { items: ["c"] })
  q = M.finishSave(q, 75, 3000)
  check("a save left out drops what the widget saved since", [M.savedSettings(q, inst.key), M.nextSave(q, items).job], [undefined, null])
  q = queueSave(q, items, folder.widgetSettings, inst.key, { items: ["d"] })
  q = M.finishSave(M.nextSave(q, items).queue, 1, 3000)
  check("so does a failed one", M.savedSettings(q, inst.key), undefined)

  q = queueSave(q, items, folder.widgetSettings, inst.key, { items: ["e"] })
  const gone = M.folderItems(["example.display", "example.stopwatch"], memo)
  check("a tile that has left drops its queued settings", [M.settleSaves(q, gone, folder.widgetSettings, 4000).entries[inst.key], M.nextSave(q, gone).job], [undefined, null])
  step = M.nextSave(q, items)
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
  check("an id the answer misses fails to load", M.resolution('["a","b"]', [{ id: "a", url: "file:///a" }]).b, { id: "b", pluginId: "b", url: "", name: "b", builtin: false, firstParty: false, clonedFrom: "", loader: false, serviceUrl: "", panelUrl: "", keepLoaded: false, manifest: null, barOnly: false })
  check("an answer that is not a list fails every tile", [M.resolution('["a"]', { a: 1 }).a.url, M.resolution('["a"]', null).a.url], ["", ""])
  check("records of ids not asked for are left out", Object.keys(M.resolution('["a"]', [{ id: "a" }, { id: "z" }])), ["a"])
  check("an id like __proto__ is just an id", Object.keys(M.resolution('["__proto__"]', [])), ["__proto__"])
  const odd = M.folderItems(["constructor"], {})
  check("widgetSettings are read as own fields only", M.settingsFor(odd, {}, odd[0].key), {})
  check("key order does not change an entry", M.entryJson({ b: 1, a: [{ d: 2, c: 3 }] }), M.entryJson({ a: [{ c: 3, d: 2 }], b: 1 }))
}

console.log("== a failed lookup is no answer")
{
  check("an error exit, broken output and no list are no answer", [M.parseAnswer(1, "[]"), M.parseAnswer(-1, ""), M.parseAnswer(0, "[{"), M.parseAnswer(0, "{}")], [null, null, null, null])
  check("a list is one", M.parseAnswer(0, '[{"id":"a"}]'), [{ id: "a" }])
  const known = M.resolution('["a","b"]', [{ id: "a", url: "file:///a", firstParty: true }, { id: "b", url: "file:///b" }])
  const kept = M.keptResolution('["a","c"]', known)
  check("what the folder knew holds", kept.a, known.a)
  check("an unknown id is a tile that failed to load", [kept.c.url, Object.keys(kept).sort()], ["", ["a", "c"]])
  check("it asks again a few times, later each time", [1, 2, 3, 4, 5].map(M.retryDelay), [1000, 5000, 20000, 60000, 0])
}

console.log("== the folder's entry for put-back")
{
  const widgets = ["example.a", { id: "example.b", n: 1 }, "example.c"]
  const settings = { "example.a": { x: 1 }, "example.gone": { y: 1 } }
  const items = M.folderItems(widgets, {})
  const entry = { id: "f", widgets, widgetSettings: settings, labels: { "example.a": SECRET }, icons: {}, columns: 3, extra: [1, false] }
  check("the entire entry, including unknown fields", M.entryWithTiles(entry, items, M.saveQueue()), entry)
  let q = queueSave(M.saveQueue(), items, settings, items[0].key, { x: 2 })
  q = queueSave(q, items, settings, items[1].key, { n: 2 })
  check("only the pending saves change", M.entryWithTiles(entry, items, q), { ...entry, widgets: ["example.a", { id: "example.b", n: 2 }, "example.c"], widgetSettings: { "example.a": { x: 2 }, "example.gone": { y: 1 } } })
  check("the original stays untouched", [entry.widgets[1].n, settings["example.a"].x], [1, 1])
  const changed = { id: "f", widgets: ["example.other", { id: "example.b", n: 9 }] }
  check("a stale queue never changes a different tile", M.entryWithTiles(changed, items, q), changed)
  check("a folder with no widgets key stays as it is", M.entryWithTiles({ id: "f" }, [], q), { id: "f" })
}

console.log("== a pending save never takes newer settings back")
// A folder whose first tile holds `settings`, as shell.json has it.
function folderWith(kind, id, settings) {
  return kind === "plain"
    ? { id: "f", widgets: [id, "example.b"], widgetSettings: { [id]: settings, "example.b": { n: 1 } }, columns: 3 }
    : { id: "f", widgets: [{ id, ...settings }, "example.b"], widgetSettings: { "example.b": { n: 1 } }, columns: 3 }
}
for (const kind of ["plain", "instance"]) {
  const folder = (settings) => folderWith(kind, "example.a", settings)
  const memo = {}
  const read = (settings) => M.folderItems(folder(settings).widgets, memo)
  const first = { x: 1 }
  const items = read(first)
  const [tile, neighbour] = items
  const save = (queue, item, values, base) => M.queueSave(queue, item.key, values, base)
  const next = (queue) => M.nextSave(queue, items)
  const land = (queue) => M.finishSave(queue, 0, 1000)
  // The copy when the bar shows `shown` and the folder reads `known` of it.
  const kept = (queue, shown, known) => M.entryWithTiles(folder(shown), read(known === undefined ? shown : known), queue)
  const label = (text) => kind + ": " + text
  const other = { x: 1, y: "changed elsewhere" }

  const waiting = save(next(save(M.saveQueue(), neighbour, { n: 2 }, { n: 1 })).queue, tile, { x: 2 }, first)
  const running = next(save(M.saveQueue(), tile, { x: 2 }, first)).queue
  const landed = land(running)
  const again = save(running, tile, { x: 3 }, first)
  check(label("settings changed elsewhere outlast a save that runs"), kept(running, other), folder(other))
  check(label("also while the folder has not caught up"), kept(running, other, first), folder(other))
  check(label("they outlast one that landed before"), kept(landed, other), folder(other))
  check(label("and newer ones of the widget that wait behind it"), kept(again, other), folder(other))
  check(label("and one that waits for another tile"), kept(waiting, other).widgets[0], folder(other).widgets[0])
  check(label("with its settings"), kept(waiting, other).widgetSettings["example.a"], folder(other).widgetSettings["example.a"])
  check(label("a save that waited still starts from what its widget changed"),
    M.nextSave(land(waiting), read(other)).job.payload.expected, first)

  check(label("a save that runs is in the copy"), kept(running, first), folder({ x: 2 }))
  check(label("so is one that landed, before the bar shows it"), kept(landed, first), folder({ x: 2 }))
  check(label("and the newest behind it"), kept(again, first), folder({ x: 3 }))
  check(label("also once the bar shows the one that runs"), kept(again, { x: 2 }), folder({ x: 3 }))
  check(label("or shows it before the folder does"), kept(again, { x: 2 }, first), folder({ x: 3 }))
  const second = next(land(again)).queue
  check(label("a second save starts from the first"), second.job.payload.expected, { x: 2 })
  check(label("it is in the copy"), kept(second, { x: 2 }), folder({ x: 3 }))
  check(label("also once it landed, before the bar shows it"), kept(land(second), { x: 2 }), folder({ x: 3 }))
  check(label("or shows neither of the two"), kept(land(second), first), folder({ x: 3 }))
  check(label("a save that failed leaves nothing"), kept(M.finishSave(running, 75, 1000), first), folder(first))

  // The same settings are not enough: it has to be the same tile.
  const swapped = folderWith(kind, "example.c", first)
  check(label("another widget in its place stays as it is"), M.entryWithTiles(swapped, items, running), swapped)
  const turned = folderWith(kind === "plain" ? "instance" : "plain", "example.a", first)
  check(label("so does the same one as the other kind of tile"), M.entryWithTiles(turned, items, running), turned)
  // Broken entries count as well, so the tiles behind them keep their places.
  const gap = (settings) => { const f = folder(settings); f.widgets.unshift(null, 7); return f }
  const behind = M.folderItems(gap(first).widgets)
  const late = M.nextSave(save(M.saveQueue(), behind[2], { x: 2 }, first), behind).queue
  check(label("a tile behind broken entries is found"), M.entryWithTiles(gap(first), behind, late), gap({ x: 2 }))
  check(label("and keeps settings changed elsewhere"), M.entryWithTiles(gap(other), behind, late), gap(other))

  const back = land(next(save(landed, tile, first, { x: 2 })).queue)
  check(label("a widget back at its old settings is settled"), M.settleSaves(back, read(first), folder(first).widgetSettings, 1100).entries[tile.key], undefined)

  // Once the folder has read a save, what the tile held before is a change.
  const shown = M.settleSaves(land(again), read({ x: 2 }), folder({ x: 2 }).widgetSettings, 1100)
  check(label("the newest settings still wait then"), kept(shown, { x: 2 }), folder({ x: 3 }))
  check(label("settings put back elsewhere outlast them"), kept(shown, first), folder(first))
  check(label("nothing new changes nothing"), M.settleSaves(shown, read({ x: 2 }), folder({ x: 2 }).widgetSettings, 1100) === shown, true)
  let far = M.saveQueue()
  for (let n = 0; n < 20; n++) far = land(next(save(far, tile, { x: 100 + n }, first)).queue)
  check(label("a folder far behind keeps what the bar shows"), kept(far, first), folder(first))
  check(label("but knows the last few saves"), kept(far, { x: 113 }), folder({ x: 119 }))
}

console.log("== what a plugin inside has besides its widget")
{
  const answer = [
    { id: "a", url: "file:///a/W.qml" },
    { id: "b", url: "file:///b/W.qml", serviceUrl: "file:///b/S.qml", keepLoaded: true, manifest: { id: "b" } },
    { id: "c", url: "file:///c/W.qml", panelUrl: "file:///c/P.qml", keepLoaded: true, manifest: { id: "c" } },
    { id: "d", url: "file:///d/W.qml", serviceUrl: "https://example.org/S.qml", panelUrl: "/d/P.qml" },
    { id: "omarchy.x", pluginId: "me.x", clonedFrom: "omarchy.x", url: "file:///x/W.qml", serviceUrl: "file:///x/S.qml", panelUrl: "file:///x/P.qml" },
    { id: "omarchy.media", firstParty: true, url: "file:///m/W.qml", barOnly: true }]
  const ids = answer.map((r) => r.id)
  const tiles = M.tiles(M.folderItems(ids.concat([{ id: "b", n: 1 }]), {}), M.resolution(JSON.stringify(ids), answer))
  const hosted = M.hostedPlugins(tiles, { right: ["z"] })
  check("only plugins with a service or a panel, each once", Object.keys(hosted), ["b", "c", "me.x"])
  check("a service that stays through a reload", hosted.b, { id: "b", clonedFrom: "", serviceUrl: "file:///b/S.qml", panelUrl: "", keepLoaded: true, manifest: { id: "b" } })
  check("a clone goes by its own id", [hosted["me.x"].id, hosted["me.x"].clonedFrom], ["omarchy.x", "omarchy.x"])
  check("nothing for a plugin the shell runs itself", Object.keys(M.hostedPlugins(tiles, { left: [], tray: [{ id: "b", n: 1 }] })), ["c", "me.x"])
  check("nothing without tiles", [Object.keys(M.hostedPlugins(null, null)), M.panelSpecs({})], [[], []])
  check("the panels, in a fixed order", M.panelSpecs(hosted).map((spec) => JSON.parse(spec)),
    [{ pluginId: "c", url: "file:///c/P.qml", keepLoaded: true }, { pluginId: "me.x", url: "file:///x/P.qml", keepLoaded: false }])
  check("a widget that works only on the bar says so", tiles.filter((tile) => tile.barOnly).map((tile) => tile.id), ["omarchy.media"])
}

console.log("== the bar's configuration as a plugin inside sees it")
{
  const folder = { id: "f", widgets: ["a", "omarchy.x", { id: "a", n: 2 }], widgetSettings: { a: { n: 1, id: "z" }, "omarchy.x": { m: 1 } } }
  const config = { position: "top", layout: { left: ["l"], right: [{ id: "r" }, folder, { id: "s" }, { id: "f", widgets: ["a"] }] } }
  const before = JSON.stringify(config)
  const text = M.barConfigJson(config, config.layout)
  const seen = M.barConfigFor(text, "f", "a", "a")
  check("its own widgets come right after the folder, with their settings", seen.layout.right.map((entry) => entry.id === "a" ? entry : entry.id),
    ["r", "f", { id: "a", n: 1 }, { id: "a", n: 2 }, "s", "f"])
  check("the rest stays, and the real one is not touched", [seen.position, seen.layout.left, JSON.stringify(config) === before], ["top", ["l"], true])
  check("no copy of any folder exposes its other tiles", seen.layout.right.filter(entry => entry.id === "f"), [{ id: "f" }, { id: "f" }])
  const many = M.barConfigFor(JSON.stringify({ layout: { left: [folder], tray: [folder] } }), "f", "a", "a")
  check("later sections do not expose folders either", many.layout.tray, [{ id: "f" }])
  const future = M.barConfigFor(JSON.stringify({ layout: { extra: [folder, "l"], right: [folder] } }), "f", "a", "a")
  check("unknown sections cannot expose tiles or outrank the visible folder", [future.layout.extra, future.layout.right.length], [[{ id: "f" }, "l"], 3])
  check("a clone finds its settings under its own id", M.barConfigFor(text, "f", "omarchy.x", "me.x").layout.right[2], { id: "me.x", m: 1 })
  check("nothing of other widgets is added", M.barConfigFor(text, "f", "q", "q").layout.right.length, 4)
  check("odd configurations", ["", M.barConfigJson(null, null), M.barConfigJson({ layout: "x" }, null), M.barConfigJson({ layout: { right: ["f"] } }, "x")].map((odd) => M.barConfigFor(odd, "f", "a", "a")),
    [{}, {}, { layout: "x" }, { layout: { right: ["f"] } }])
  check("the layout is the one the bar shows, not the shell's copy of an earlier one", M.barConfigFor(M.barConfigJson({ position: "top", layout: { right: ["f", "a"] } }, { right: [{ id: "f", widgets: ["a"] }] }), "f", "a", "a"),
    { position: "top", layout: { right: [{ id: "f" }, { id: "a" }] } })
  check("a new copy of the same is no change", M.barConfigJson(config, config.layout) === M.barConfigJson(JSON.parse(before), JSON.parse(before).layout), true)
  check("what is on the bar itself", ["l", "a", "f", "constructor", ""].map((id) => M.onBar(config.layout, id)), [true, false, true, false, false])
  check("and in an odd layout nothing is", [M.onBar(null, "a"), M.onBar({ right: "a" }, "a"), M.onBar("a", "a")], [false, false, false])
}

console.log("== a plugin's own entry points")
{
  const manifest = { id: "a", __sourceDir: "/home/me/My plugins/a#1/", entryPoints: { panel: "ui/Panel 1.qml", bad: "../x.qml", odd: 1 } }
  check("their URLs", M.entryPointUrl(manifest, "panel"), "file:///home/me/My%20plugins/a%231/ui/Panel%201.qml")
  check("none outside its folder, and none it does not have", ["bad", "odd", "service", "constructor", ""].map((kind) => M.entryPointUrl(manifest, kind)), ["", "", "", "", ""])
  check("none without a manifest", M.entryPointUrl(null, "panel"), "")
}

console.log("== the folder a hotkey means")
{
  const at = (open, focused) => M.pickCopy(["DP-1", "DP-2", "DP-3"].map((screen, i) => ({ screen, open: open.includes(i) })), focused)
  check("the one that is open, wherever the focus is", [at([2], "DP-1"), at([1], "")], [2, 1])
  check("else the one on the monitor with the focus", [at([], "DP-2"), at([], "DP-3")], [1, 2])
  check("of several open ones, the one with the focus", at([0, 2], "DP-3"), 2)
  check("the first when the focus is unknown or has no bar", [at([], ""), at([], null), at([], "HDMI-1"), at([1, 2], "DP-1")], [0, 0, 0, 1])
  check("a folder that is gone does not count", [M.pickCopy([null, { screen: "DP-2" }], "DP-1"), M.pickCopy([null], "x"), M.pickCopy(null, "x")], [1, -1, -1])
}

console.log("== what a widget inside may ask the shell for")
{
  const third = { id: "x.y", pluginId: "x.y", firstParty: false, clonedFrom: "" }
  const clone = { id: "omarchy.audio", pluginId: "me.audio", firstParty: false, clonedFrom: "omarchy.audio" }
  check("itself under every id it goes by", ["omarchy.audio", "me.audio", "x.y", ""].map((id) => M.isSelf(clone, id)), [true, true, false, false])
  check("also a clone that is inside under its own id", ["omarchy.audio", "me.audio", "omarchy.media"].map((id) => M.isSelf({ ...clone, id: "me.audio" }, id)), [true, true, false])
  check("a third-party widget opens no other plugin", ["summon", "hide", "toggle"].map((m) => M.mayCall(third, m, "omarchy.menu")), [false, false, false])
  check("a built-in may", M.mayCall({ firstParty: true }, "toggle", "omarchy.menu"), true)
  check("a clone opens what its original opens, no more", [M.mayCall(clone, "summon", "omarchy.osd"), M.mayCall(clone, "hide", "omarchy.osd"), M.mayCall(clone, "summon", "omarchy.menu")], [true, false, false])
  check("an odd source gives no right", M.mayCall({ clonedFrom: "constructor" }, "summon", "omarchy.osd"), false)
  check("a call target must be a fixed string", M.mayCall(clone, "summon", { toString() { return "omarchy.osd" } }), false)
}

console.log("== dragging between the bar and the folder")
{
  check("custom modules are told apart", [{ id: "a", type: "command" }, { id: "a", exec: "date" }, { id: "a", source: "A.qml" }, { id: "a", type: "" }, "a"].map(M.isCustomModule), [true, true, true, false, false])
  const layout = { left: [{ id: "s" }], right: [{ id: "s" }, "a", { id: "s" }, { id: "t", n: 1, m: 2 }, "t"] }
  check("equal entries are counted by their place", [0, 1, 2].map((n) => M.entryPosition(layout, "right", { id: "s" }, n)), [1, 2, -1])
  check("entries with other settings are told apart by them", [M.entryPosition(layout, "right", { m: 2, id: "t", n: 1 }, 0), M.entryPosition(layout, "right", { id: "t" }, 0)], [0, 1])
  check("an entry the layout does not hold has no place", [M.entryPosition(layout, "right", { id: "t", n: 9 }, 0), M.entryPosition({ right: "s" }, "right", "s", 0), M.entryPosition(null, "right", "s", 0)], [-1, -1, -1])
  check("the place of the folder itself", [M.entryPlace(layout, "right", "s", 1), M.entryPlace(layout, "left", "s", 0), M.entryPlace(layout, "center", "s", 0)], [{ index: 2, count: 3 }, { index: 0, count: 3 }, { index: -1, count: 3 }])
  const before = M.iconArea(100, 0, 24, 26, false)
  const after = M.iconArea(127, 0, 24, 26, false)
  const point = { x: 120, y: 10 }
  check("both halves of the icon count", [M.dropArea(null, before, { x: 101, y: 10 }), M.dropArea(null, before, { x: 123, y: 10 })], [before, before])
  check("and still do when the bar moves the icon away", M.dropArea(before, after, point), before)
  check("until the pointer leaves it", M.dropArea(before, after, { x: 90, y: 10 }), null)
  const passing = M.iconArea(112, 0, 24, 26, false)
  check("an icon that still moves under the pointer does not", M.dropArea(passing, before, point, false), passing)
  check("where it comes to rest there does", M.dropArea(passing, before, point, true), before)
  check("an icon at rest elsewhere changes nothing", [M.dropArea(before, after, point, true), M.dropArea(null, after, point, true)], [before, null])
  check("whether it moved since the look before", [M.samePlace(before, M.iconArea(100.4, 0, 24, 26, false)), M.samePlace(before, M.iconArea(101, 0, 24, 26, false)),
    M.samePlace(before, M.iconArea(100, 1, 24, 26, false)), M.samePlace(before, null)], [true, false, false, false])
  check("on a vertical bar the tolerance is across it", M.iconArea(0, 100, 26, 24, true), { x: -13, y: 100, width: 52, height: 24 })

  check("an entry travels in one variable", M.entryEnvironment('{"id":"a"}'), { BAR_FOLDER_ENTRY: '{"id":"a"}' })
  const long = "x" + "\ud83d\ude00".repeat(45000) + "\u00e4".repeat(40000) + "\u20ac".repeat(20000)
  const pieces = M.entryEnvironment(long)
  check("a longer one goes on in the next", Object.keys(pieces), ["BAR_FOLDER_ENTRY", "BAR_FOLDER_ENTRY_2", "BAR_FOLDER_ENTRY_3"])
  check("nothing of it is lost", Object.values(pieces).join("") === long, true)
  check("no piece is larger than one variable may be, or ends within a character", Object.values(pieces)
    .every(piece => Buffer.byteLength(piece) <= 120000 && Buffer.from(piece).toString() === piece), true)
  check("nine pieces are the most", [Object.keys(M.entryEnvironment("x".repeat(9 * 120000))).length, M.entryEnvironment("x".repeat(9 * 120000 + 1))], [9, null])

  check("a notification has the name as it is", M.noticeName("Sunset <Night> & Light"), "Sunset <Night> & Light")
  check("on one line", M.noticeName("  Two\nlines,\ttab\u0000and\u009b more\u2028"), "Two lines, tab and more")
  check("up to 60 characters", M.noticeName("x".repeat(60)), "x".repeat(60))
  check("a longer one is cut", M.noticeName("x".repeat(61)), "x".repeat(59) + "\u2026")
  check("not within a character", M.noticeName("\ud83c\udf19".repeat(200000)), "\ud83c\udf19".repeat(59) + "\u2026")
}

console.log("passed=" + pass + " failed=" + fail)
process.exit(fail === 0 ? 0 : 1)
