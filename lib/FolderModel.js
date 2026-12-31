// The tiles of Bar Folder, each under a key it keeps while it moves about the
// folder or its settings change, the way the bar keeps its own widgets
// (BarModel.layoutWidgets in the shell). A widget hosted in the folder is
// bound to its tile's key, never to a position: it reads and saves only its
// own entry, however the list changes before the folder catches up with it.
// A key is only ever handed on within one widget id, so no widget can end up
// with the entry of another.
//
// Plain functions; tests/test-folder-model.js loads this file under Node.

function isPlainObject(value) {
  return !!value && typeof value === "object" && !Array.isArray(value)
}

function has(map, key) {
  return !!map && Object.prototype.hasOwnProperty.call(map, key)
}

// An entry of `map` itself, never one every object has, such as
// "constructor"; undefined when there is none.
function own(map, key) {
  return isPlainObject(map) && has(map, key) ? map[key] : undefined
}

// Settings arrays arrive in QML as lists, which Array.isArray rejects.
function listOf(value) {
  if (!value || typeof value !== "object" || typeof value.length !== "number") return []
  var out = []
  for (var i = 0; i < value.length; i++) out.push(value[i])
  return out
}

// A plain copy, detached from QML and from the caller's objects.
function copy(value) {
  var json = JSON.stringify(value)
  return json === undefined ? null : JSON.parse(json)
}

// JSON text that does not depend on the order of an object's keys.
function entryJson(value) {
  if (Array.isArray(value)) return "[" + value.map(entryJson).join(",") + "]"
  if (isPlainObject(value))
    return "{" + Object.keys(value).sort().map(function(key) { return JSON.stringify(key) + ":" + entryJson(value[key]) }).join(",") + "}"
  var json = JSON.stringify(value)
  return json === undefined ? "null" : json
}

// One item per entry of the folder's `widgets`, in order:
//   { key, id, own, settings, entry, index }
// `entry` is the entry as stored and `index` its place in `widgets`. A plain
// id keeps its inline bar settings in widgetSettings[id]; an object holds its
// own (`own`), {id, ...settings}, as every further instance of a widget does.
//
// `memo` carries the keys from one call to the next. An entry keeps its key
// while its id stays: first an unchanged entry in its old place, then one
// that moved, then one whose settings changed in its place, then one that
// moved and changed. Anything else is a new tile under a new key. Keys are
// matched within the same id only.
function folderItems(widgets, memo) {
  var state = memo || {}
  var previous = state.items || Object.create(null)
  var planned = []
  var list = listOf(widgets)
  for (var i = 0; i < list.length; i++) {
    var entry = copy(list[i])
    var own = !!entry && typeof entry === "object"
    var settings = null
    var id
    if (own) {
      settings = copy(entry)
      id = String(settings.id || "")
      delete settings.id
    } else {
      id = String(entry)
    }
    planned.push({ key: "", id: id, own: own, settings: settings, entry: entry, index: i, json: entryJson(entry) })
  }

  var byId = Object.create(null)
  for (var old in previous) (byId[previous[old].id] || (byId[previous[old].id] = [])).push(old)
  var taken = Object.create(null)
  function take(fits) {
    planned.forEach(function(plan) {
      if (plan.key) return
      var keys = (byId[plan.id] || []).filter(function(key) { return !taken[key] && fits(plan, previous[key]) })
      if (keys.length === 0) return
      var inPlace = keys.filter(function(key) { return previous[key].index === plan.index })
      var key = inPlace.length > 0 ? inPlace[0] : keys[0]
      taken[key] = true
      plan.key = key
    })
  }
  take(function(plan, was) { return was.json === plan.json && was.index === plan.index })
  take(function(plan, was) { return was.json === plan.json })
  take(function(plan, was) { return was.index === plan.index })
  take(function() { return true })

  var next = Object.create(null)
  var items = []
  planned.forEach(function(plan) {
    if (!plan.key) {
      state.serial = (state.serial || 0) + 1
      plan.key = plan.id + "#" + state.serial
    }
    next[plan.key] = { id: plan.id, json: plan.json, index: plan.index }
    items.push({ key: plan.key, id: plan.id, own: plan.own, settings: plan.settings, entry: plan.entry, index: plan.index })
  })
  state.items = next
  return items
}

function itemFor(items, key) {
  var list = items || []
  for (var i = 0; i < list.length; i++) if (list[i].key === key) return list[i]
  return null
}

// The inline bar settings of the tile under `key`. null once the tile has
// left the folder: its widget keeps what it had and reads nothing else.
function settingsFor(items, widgetSettings, key) {
  var item = itemFor(items, key)
  if (!item) return null
  if (item.own) return item.settings
  var saved = has(widgetSettings, item.id) ? widgetSettings[item.id] : null
  return isPlainObject(saved) ? saved : {}
}

// ---- saving the settings of the widgets inside ------------------------------
// A widget inside the folder saves its inline settings through layout.sh
// `settings`: a change of that one tile in the current shell.json, under the
// lock every layout change takes, and only while the tile still holds the
// settings the save started from. The folder runs these saves one at a time,
// oldest first, and a widget that saves again before its last save ran sends
// only its newest settings. Until shell.json shows what a widget saved, the
// widget keeps reading that (savedSettings), so a folder that has not caught
// up yet never hands it its old settings again.
//
// The queue is plain data, replaced on every change:
//   { order: [key, ...]       tiles with settings not sent yet, oldest first
//     entries: { key: entry }
//     job: null | { key, id, from, payload } }      the save that runs
//   entry: { values, queued, running, held, savedAt }
//     values   what the widget saved last; it reads that until it settles
//     queued   `values` are not sent yet
//     running  the save that runs is this tile's
//     held     what shell.json has held for the tile since the widget saved,
//              oldest first: the settings from before, then those of each save
//              that landed. It starts at the newest that the folder has read.
//     savedAt  when its last save landed (ms), 0 before

// How long a save that landed waits for shell.json to show it, before the
// widget reads shell.json again.
var SAVE_SETTLE_MS = 5000

// How many saves of one tile the folder may be behind shell.json and still
// tell them from a change made elsewhere.
var HELD_MAX = 8

function saveQueue() {
  return { order: [], entries: Object.create(null), job: null }
}

function nextQueue(queue) {
  var q = queue || saveQueue()
  var entries = Object.create(null)
  for (var key in q.entries) entries[key] = q.entries[key]
  return { order: q.order.slice(), entries: entries, job: q.job }
}

function dropEntry(queue, key) {
  delete queue.entries[key]
  var at = queue.order.indexOf(key)
  if (at !== -1) queue.order.splice(at, 1)
}

// A tile entry {id, ...settings}; a settings key named "id" never renames it.
function withId(id, settings) {
  var entry = { id: id }
  for (var name in settings) if (name !== "id") entry[name] = settings[name]
  return entry
}

// The widget under `key` saved `values` while the folder read `stored` for its
// tile (settingsFor). They wait behind the save that runs; newer settings of
// the same tile replace those not sent yet.
function queueSave(queue, key, values, stored) {
  var clean = {}
  if (values && typeof values === "object")
    for (var name in values) if (name !== "id") clean[name] = values[name]
  var next = nextQueue(queue)
  var was = next.entries[key] || null
  next.entries[key] = {
    values: copy(clean) || {}, queued: true, running: !!was && was.running,
    held: was ? was.held : [copy(stored) || {}], savedAt: was ? was.savedAt : 0
  }
  if (next.order.indexOf(key) === -1) next.order.push(key)
  return next
}

// What the widget under `key` reads while a save of its own is queued, runs
// or waits for shell.json to show it; undefined otherwise.
function savedSettings(queue, key) {
  var entry = queue && queue.entries ? queue.entries[key] : null
  return entry ? entry.values : undefined
}

// The next save to run, oldest first: { queue, job }, where job is null when
// a save runs already or none waits. A tile that has left the folder drops
// its settings. The save names its tile by its place in `widgets` and as
// shell.json holds it, with the settings it started from: those of the tile's
// last save that landed, else those from before the widget saved. Settings
// that changed elsewhere while it waited are not those, so layout.sh keeps them.
function nextSave(queue, items) {
  if (!queue || queue.job) return { queue: queue, job: null }
  var next = nextQueue(queue)
  while (next.order.length > 0) {
    var key = next.order.shift()
    var entry = next.entries[key]
    if (!entry || !entry.queued) continue
    var item = itemFor(items, key)
    if (!item) {
      delete next.entries[key]
      continue
    }
    var expected = copy(entry.held[entry.held.length - 1])
    var job = {
      key: key, id: item.id, from: item.index,
      payload: { tile: item.own ? withId(item.id, expected) : item.id, expected: expected, values: entry.values }
    }
    next.entries[key] = { values: entry.values, queued: false, running: true, held: entry.held, savedAt: entry.savedAt }
    next.job = job
    return { queue: next, job: job }
  }
  return { queue: next, job: null }
}

// The save that ran ended with layout.sh's exit status `code`: 0 saved, 75
// left out (the tile has left the folder, or its settings changed
// meanwhile), anything else failed. When it did not land, the tile's widget
// lets go of everything it saved since and reads what shell.json holds.
function finishSave(queue, code, now) {
  if (!queue || !queue.job) return queue
  var next = nextQueue(queue)
  var job = next.job
  next.job = null
  var entry = next.entries[job.key]
  if (!entry) return next
  if (code === 0)
    next.entries[job.key] = {
      values: entry.values, queued: entry.queued, running: false,
      held: entry.held.concat([job.payload.values]).slice(-HELD_MAX), savedAt: now
    }
  else
    dropEntry(next, job.key)
  return next
}

// Where `settings` come last in `held` (see the queue), -1 when they are none
// of a tile's own.
function heldAt(held, settings) {
  return held.map(entryJson).lastIndexOf(entryJson(settings))
}

// Lets go of saves that shell.json shows now, that waited for it longer than
// SAVE_SETTLE_MS, or whose tile has left the folder. The others let go of what
// the tile held before the settings shown now. The same queue when nothing
// changes.
function settleSaves(queue, items, widgetSettings, now) {
  if (!queue) return queue
  var next = nextQueue(queue)
  var changed = false
  for (var key in queue.entries) {
    var entry = queue.entries[key]
    var left = !itemFor(items, key)
    var shown = left ? -1 : heldAt(entry.held, settingsFor(items, widgetSettings, key))
    if (!entry.running && (left || !entry.queued
        && (shown === entry.held.length - 1 || now - entry.savedAt >= SAVE_SETTLE_MS))) dropEntry(next, key)
    else if (shown > 0)
      next.entries[key] = { values: entry.values, queued: entry.queued, running: entry.running, held: entry.held.slice(shown), savedAt: entry.savedAt }
    else continue
    changed = true
  }
  return changed ? next : queue
}

// Whether a save that landed still waits for shell.json to show it.
function savesSettling(queue) {
  if (!queue) return false
  for (var key in queue.entries) {
    var entry = queue.entries[key]
    if (!entry.queued && !entry.running) return true
  }
  return false
}

// The tile as shell.json holds it once the saves queued for it have run. A
// drag sends it along (BAR_FOLDER_ENTRY), and layout.sh moves the tile only
// while its place still holds exactly that.
function movedTile(queue, item) {
  if (!item) return null
  var entry = queue && queue.entries ? queue.entries[item.key] : null
  return item.own && entry ? withId(item.id, entry.values) : item.entry
}

// A recovery copy starts with the whole slot entry, not a reconstruction
// from the tiles that happen to be visible. It takes a save that the slot does
// not show yet only for the same tile, and only while the slot holds what that
// save started from or what the widget saved before. Settings that changed
// elsewhere stay, as layout.sh would leave the save out.
function entryWithTiles(entry, items, queue) {
  var result = copy(entry)
  if (!result || !Array.isArray(result.widgets)) return result
  var tiles = folderItems(result.widgets)
  items.forEach(function(item) {
    var saved = queue && queue.entries ? queue.entries[item.key] : null
    var tile = tiles[item.index]
    if (!saved || !tile || tile.id !== item.id || tile.own !== item.own) return
    // The save that runs may have landed already.
    var held = saved.running ? saved.held.concat([queue.job.payload.values]) : saved.held
    if (heldAt(held, settingsFor(tiles, result.widgetSettings, tile.key)) === -1) return
    if (item.own) result.widgets[item.index] = movedTile(queue, item)
    else {
      if (!isPlainObject(result.widgetSettings)) result.widgetSettings = {}
      Object.defineProperty(result.widgetSettings, item.id, { value: copy(saved.values), enumerable: true, configurable: true, writable: true })
    }
  })
  return result
}

// ---- looking the widgets up -------------------------------------------------

// The ids the resolver gets, and the set its answer is matched against: each
// once, sorted, without empty ids (no tile stands for those).
function idSet(items) {
  var seen = Object.create(null)
  var ids = []
  var list = items || []
  list.forEach(function(item) {
    if (item.id === "" || seen[item.id]) return
    seen[item.id] = true
    ids.push(item.id)
  })
  ids.sort()
  return JSON.stringify(ids)
}

function record(id, found) {
  var r = isPlainObject(found) ? found : {}
  return {
    id: id,
    pluginId: typeof r.pluginId === "string" && r.pluginId !== "" ? r.pluginId : id,
    url: typeof r.url === "string" ? r.url : "",
    name: typeof r.name === "string" && r.name !== "" ? r.name : id,
    builtin: r.builtin === true,
    firstParty: r.firstParty === true,
    clonedFrom: typeof r.clonedFrom === "string" ? r.clonedFrom : "",
    loader: r.loader === true,
    serviceUrl: typeof r.serviceUrl === "string" ? r.serviceUrl : "",
    panelUrl: typeof r.panelUrl === "string" ? r.panelUrl : "",
    keepLoaded: r.keepLoaded === true,
    manifest: isPlainObject(r.manifest) ? r.manifest : null,
    barOnly: r.barOnly === true
  }
}

// What resolve-widgets.sh answered (its output, parsed) for the ids in `set`
// (as idSet gives them), as a map from id to record. Every id in the set gets
// a record; one the answer misses, or an answer that is not a list, is a tile
// that failed to load.
function resolution(set, answer) {
  var ids = []
  try {
    ids = JSON.parse(set)
  } catch (e) {
    ids = []
  }
  var found = Object.create(null)
  listOf(answer).forEach(function(r) {
    if (isPlainObject(r) && typeof r.id === "string" && !found[r.id]) found[r.id] = r
  })
  // No prototype, so an id such as "__proto__" is just an id.
  var out = Object.create(null)
  listOf(ids).forEach(function(id) {
    if (typeof id === "string" && id !== "") out[id] = record(id, found[id])
  })
  return out
}

// A resolver run for the ids `set` ended with `answer`. It counts only while
// `set` is still the folder's ids (`current`): a run for ids that changed in
// the meantime may not hold for the ids still there either (a clone stands in
// for a built-in only while it is in the folder too), so it gives null, and
// the caller resolves the current ids.
function finishRun(set, current, answer) {
  return set === current ? resolution(set, answer) : null
}

// What the folder goes on with when a run for the ids `set` failed: what it
// knew about them (`known`, a resolution) holds. An id it knows nothing about
// is a tile that failed to load, so that it can still be dragged out.
function keptResolution(set, known) {
  var records = []
  for (var id in known) records.push(known[id])
  return resolution(set, records)
}

// What the resolver printed, parsed, or null when the run failed: it ended
// with an error, or what it printed is no list. A failed run says nothing
// about any widget, so the folder keeps what it knew and asks again.
function parseAnswer(code, text) {
  if (code !== 0) return null
  try {
    var answer = JSON.parse(String(text || ""))
    return Array.isArray(answer) ? answer : null
  } catch (e) {
    return null
  }
}

// How long to wait before asking again after the `failures`th failed run in a
// row (from 1), in ms; 0 once asking again and again is no use. A change of
// shell.json or of the folder asks again anyway.
function retryDelay(failures) {
  return [1000, 5000, 20000, 60000][failures - 1] || 0
}

// The tiles, in the folder's order: every item whose id the accepted
// resolution covers, under the item's key, with that id's record.
function tiles(items, resolved) {
  var out = []
  var list = items || []
  list.forEach(function(item) {
    if (item.id === "" || !has(resolved, item.id)) return
    var r = resolved[item.id]
    out.push({
      key: item.key, id: item.id, pluginId: r.pluginId, url: r.url, name: r.name,
      builtin: r.builtin, firstParty: r.firstParty, clonedFrom: r.clonedFrom, loader: r.loader,
      serviceUrl: r.serviceUrl, panelUrl: r.panelUrl, keepLoaded: r.keepLoaded, manifest: r.manifest, barOnly: r.barOnly
    })
  })
  return out
}

// One string per hosted widget, sorted, so a reorder changes none of them:
// what the widget is built from. A widget lives as long as its string; a
// tile that comes to resolve to another plugin gets a new widget.
function hostSpecs(list) {
  return (list || []).map(function(tile) {
    return JSON.stringify({
      key: tile.key, id: tile.id, pluginId: tile.pluginId, url: tile.url, builtin: tile.builtin === true,
      firstParty: tile.firstParty === true, clonedFrom: tile.clonedFrom || "", loader: tile.loader === true,
      barOnly: tile.barOnly === true
    })
  }).sort()
}

// One per HostedWidget. The delegate's modelData can be written through
// its visual parent, but a change of identity needs a new delegate. Capture
// the first spec only; all its fields are primitives (see hostSpecs).
function pinHost() {
  var original = null
  return function(text) {
    if (!original && text) original = Object.freeze(JSON.parse(text))
    return original || {}
  }
}

// ---- what a plugin inside has besides its widget -----------------------------
// Its service and its own panel or overlay, which FolderService runs while the
// plugin lives in the folder and not on the bar.

function fileUrl(value) {
  var url = String(value || "")
  return url.indexOf("file://") === 0 ? url : ""
}

// Whether the plugin `id` has a place on the bar itself, by its layout.
function onBar(layout, id) {
  return SECTIONS.some(function(section) {
    return listOf(own(layout, section)).some(function(entry) { return entryId(entry) === id })
  })
}

// The plugins among `tiles` with such parts, each once whatever number of its
// widgets is inside:
//   { pluginId: { id, clonedFrom, serviceUrl, panelUrl, keepLoaded, manifest } }
// A plugin that is on the bar by now (`layout`) is the shell's to run.
function hostedPlugins(list, layout) {
  var out = Object.create(null)
  listOf(list).forEach(function(tile) {
    if (!tile || !tile.pluginId || out[tile.pluginId]) return
    var service = fileUrl(tile.serviceUrl)
    var panel = fileUrl(tile.panelUrl)
    if ((!service && !panel) || onBar(layout, tile.pluginId)) return
    out[tile.pluginId] = {
      id: tile.id, clonedFrom: tile.clonedFrom || "", serviceUrl: service, panelUrl: panel,
      keepLoaded: tile.keepLoaded === true, manifest: tile.manifest || null
    }
  })
  return out
}

// One string per panel or overlay among them, sorted: what it is loaded from.
// A panel lives as long as its string.
function panelSpecs(hosted) {
  var specs = []
  for (var id in hosted)
    if (hosted[id].panelUrl) specs.push(JSON.stringify({ pluginId: id, url: hosted[id].panelUrl, keepLoaded: hosted[id].keepLoaded }))
  return specs.sort()
}

// The URL of a plugin's entry point, as the shell's registry gives it to that
// plugin; "" when there is none.
function entryPointUrl(manifest, kind) {
  var dir = String(own(manifest, "__sourceDir") || "").replace(/\/+$/, "")
  var entry = own(own(manifest, "entryPoints"), String(kind || ""))
  if (dir === "" || typeof entry !== "string" || entry === "" || entry.indexOf("..") !== -1) return ""
  return "file://" + (dir + "/" + entry).split("/").map(encodeURIComponent).join("/")
}

// The bar's configuration as text: the shell's copy for plugins (`config`)
// with the layout the bar shows (`layout`). The shell refreshes its copy while
// it still takes a change in, so the layout in there can be one change behind.
// It also hands out new copies of the same many times over; as text they are
// no change.
function barConfigJson(config, layout) {
  var out = copy(config)
  if (!isPlainObject(out)) out = {}
  var shown = copy(layout)
  if (isPlainObject(shown)) out.layout = shown
  return JSON.stringify(out)
}

// That configuration (`text`) as a plugin inside the folder sees it: with the
// plugin's own widgets on the bar, right after the folder, each with the
// settings of its tile. That is where a plugin looks for its settings.
function barConfigFor(text, folderId, id, pluginId) {
  var out = JSON.parse(text || "{}")
  if (!isPlainObject(out.layout)) return out
  // Match layout.sh: known bar sections first, then any additional ones.
  var sections = SECTIONS.concat(Object.keys(out.layout).filter(function(name) { return SECTIONS.indexOf(name) < 0 }))
  var added = false
  for (var s = 0; s < sections.length; s++) {
    var list = out.layout[sections[s]]
    if (!Array.isArray(list)) continue
    for (var i = 0; i < list.length; i++) {
      if (entryId(list[i]) !== folderId) continue
      // Otherwise the unfiltered folder alongside the plugin's own entries
      // would still give it every other tile's settings. Cover duplicates too.
      var folder = list[i]
      if (isPlainObject(folder)) list[i] = { id: folderId }
      if (added) continue
      added = true
      var items = folderItems(own(folder, "widgets"), {})
      var inside = items.filter(function(item) { return item.id === id }).map(function(item) {
        return withId(pluginId || id, settingsFor(items, own(folder, "widgetSettings"), item.key))
      })
      list = list.slice(0, i + 1).concat(inside, list.slice(i + 1))
      out.layout[sections[s]] = list
      i += inside.length
    }
  }
  return out
}

// ---- the folders on several monitors ------------------------------------------
// There is a bar, and so a folder, on every monitor. Which of them a call
// without a mouse means, as the shell picks one for its own panels
// (BarModel.pickPanelSlot): one that shows what the call is about, so that it
// closes what the user sees; else the one on the monitor with the focus; else
// the first. The answer is its place in `rows`, each null or { screen, open },
// and -1 when there is none.
function pickCopy(rows, focused) {
  var list = listOf(rows)
  var screen = String(focused || "")
  var places = []
  list.forEach(function(row, i) { if (row) places.push(i) })
  function prefer(test) {
    var some = places.filter(function(i) { return test(list[i]) })
    if (some.length > 0) places = some
  }
  prefer(function(row) { return row.open === true })
  prefer(function(row) { return screen !== "" && row.screen === screen })
  return places.length > 0 ? places[0] : -1
}

// ---- what a widget inside may ask the shell for ------------------------------
// As on the bar (PluginShellApi and pluginCloneMaySummon in the shell): a
// built-in widget may open, close and toggle any plugin, a third-party one only
// itself. A clone of a built-in may also open what its original opens.
var CLONE_SUMMONS = {
  "omarchy.audio": ["omarchy.osd"],
  "omarchy.media": ["omarchy.osd"],
  "omarchy.monitor": ["omarchy.osd"],
  "omarchy.network": ["omarchy.speedtest", "omarchy.wifiqr"]
}

// Whether `id` names the plugin behind `tile` itself: its widget id, its
// plugin id, or the built-in it is a clone of, whose id a clone's code keeps
// using.
function isSelf(tile, id) {
  var key = String(id || "")
  return !!tile && key !== "" && (key === tile.id || key === tile.pluginId || key === tile.clonedFrom)
}

// Whether the widget behind `tile` may call `method` (summon, hide or toggle)
// for the plugin `id`, which is not itself.
function mayCall(tile, method, id) {
  // An object can give different answers when checked and when dispatched.
  if (!tile || typeof id !== "string") return false
  if (tile.firstParty === true) return true
  return method === "summon" && listOf(own(CLONE_SUMMONS, tile.clonedFrom)).indexOf(String(id || "")) !== -1
}

// ---- dragging between the bar and the folder ---------------------------------

// Every section of the bar, in the order layout.sh counts entries in.
var SECTIONS = ["left", "centerBegin", "center", "centerEnd", "right", "tray"]

function entryId(entry) {
  return isPlainObject(entry) ? String(entry.id || "") : String(entry || "")
}

// A bar entry as text to compare; a plain id is the same as { id } alone.
function barEntryJson(entry) {
  var plain = copy(entry)
  return entryJson(isPlainObject(plain) ? plain : { id: String(plain || "") })
}

// A custom module of the bar: an entry with a `type`, a command (`exec`) or a
// QML file (`source`) of its own (BarModel.customModuleType in the shell). The
// bar draws it from its entry and no plugin stands behind it, so it cannot
// live in the folder.
function isCustomModule(entry) {
  return isPlainObject(entry) && !!(String(entry.type || "") || entry.exec || entry.source)
}

// Which of all bar entries with the id of `entry`, counted from 0 in bar
// order, is the one a slot in `section` shows. Entries with other settings are
// told apart by them; equal ones, two spacers say, by `place`, the slot's
// place (from 0) among the slots of the section that show an equal entry. -1
// when the layout has no such entry.
function entryPosition(layout, section, entry, place) {
  var id = entryId(entry)
  var want = barEntryJson(entry)
  var equal = 0
  var n = 0
  if (!layout || id === "") return -1
  for (var s = 0; s < SECTIONS.length; s++) {
    var list = listOf(layout[SECTIONS[s]])
    for (var i = 0; i < list.length; i++) {
      if (entryId(list[i]) !== id) continue
      if (SECTIONS[s] === section && barEntryJson(list[i]) === want && equal++ === place) return n
      n++
    }
  }
  return -1
}

// The place (from 0) of the nth entry with the id `id` in `section`, and how
// many entries with that id the whole bar holds: { index, count }.
function entryPlace(layout, section, id, nth) {
  var list = listOf(layout ? layout[section] : null).map(entryId)
  var index = -1
  for (var i = 0, seen = 0; i < list.length; i++)
    if (list[i] === id && seen++ === nth) index = i
  var count = 0
  SECTIONS.forEach(function(name) {
    listOf(layout ? layout[name] : null).forEach(function(entry) { if (entryId(entry) === id) count++ })
  })
  return { index: index, count: count }
}

// The part of the bar where a drop counts as one on the folder icon: the icon
// itself along the bar and, as a hand is easily a little off there, half an
// icon more on either side across it.
function iconArea(x, y, width, height, vertical) {
  var more = (vertical ? width : height) / 2
  return vertical ? { x: x - more, y: y, width: width + 2 * more, height: height }
                  : { x: x, y: y - more, width: width, height: height + 2 * more }
}

function contains(area, point) {
  return !!area && !!point && point.x >= area.x && point.x <= area.x + area.width
    && point.y >= area.y && point.y <= area.y + area.height
}

// The area that holds a dragged bar icon over the folder, or null when it is
// not over it. While a widget is dragged, the bar opens room for it beside the
// nearest widget, and once the pointer passes the middle of the folder icon
// that room changes sides and moves the icon away. So the place where the
// pointer was on the icon keeps counting until the pointer leaves it, and so
// does the icon where it is now. The icon may still be moving when the pointer
// comes onto it; once it `rests` under the pointer, that is the place.
function dropArea(area, icon, point, rests) {
  if (contains(icon, point) && (rests || !contains(area, point))) return icon
  return contains(area, point) ? area : null
}

// Whether the icon is where it was at the look before.
function samePlace(icon, before) {
  return !!icon && !!before && Math.abs(icon.x - before.x) < 0.5 && Math.abs(icon.y - before.y) < 0.5
}

// What moves travels to layout.sh in its environment, as JSON (`text`). Linux
// takes 128 KiB for one variable, its name included, so a longer entry goes on
// in more of them. null for one that is too long for that as well.
var PIECE_MAX = 120000
var PIECES = ["BAR_FOLDER_ENTRY"].concat([2, 3, 4, 5, 6, 7, 8, 9].map(function(n) { return "BAR_FOLDER_ENTRY_" + n }))

function entryEnvironment(text) {
  var out = {}
  var rest = String(text)
  for (var n = 0; n < PIECES.length; n++) {
    var end = pieceLength(rest)
    out[PIECES[n]] = rest.slice(0, end)
    rest = rest.slice(end)
    if (rest === "") return out
  }
  return null
}

// How many of the first characters of `text` take PIECE_MAX bytes at most.
// Never one half of a surrogate pair, which is no text of its own.
function pieceLength(text) {
  var bytes = 0
  for (var i = 0; i < text.length; i++) {
    var code = text.charCodeAt(i)
    var pair = code >= 0xd800 && code < 0xdc00 && i + 1 < text.length
    bytes += pair ? 4 : code < 0x80 ? 1 : code < 0x800 ? 2 : 3
    if (bytes > PIECE_MAX) return i
    if (pair) i++
  }
  return text.length
}

// A plugin's name as a notification shows it: one line, and never too long for
// a variable or an argument, as a name from a manifest could be.
var NAME_MAX = 60

function noticeName(name) {
  var letters = Array.from(String(name).replace(/[\s\u0000-\u001f\u007f-\u009f]+/g, " ").trim())
  if (letters.length <= NAME_MAX) return letters.join("")
  return letters.slice(0, NAME_MAX - 1).join("").trim() + "\u2026"
}

if (typeof module !== "undefined") {
  module.exports = {
    own: own,
    listOf: listOf,
    entryJson: entryJson,
    folderItems: folderItems,
    itemFor: itemFor,
    settingsFor: settingsFor,
    SAVE_SETTLE_MS: SAVE_SETTLE_MS,
    saveQueue: saveQueue,
    queueSave: queueSave,
    savedSettings: savedSettings,
    nextSave: nextSave,
    finishSave: finishSave,
    settleSaves: settleSaves,
    savesSettling: savesSettling,
    withId: withId,
    movedTile: movedTile,
    entryWithTiles: entryWithTiles,
    idSet: idSet,
    resolution: resolution,
    finishRun: finishRun,
    keptResolution: keptResolution,
    parseAnswer: parseAnswer,
    retryDelay: retryDelay,
    tiles: tiles,
    hostSpecs: hostSpecs,
    onBar: onBar,
    hostedPlugins: hostedPlugins,
    panelSpecs: panelSpecs,
    entryPointUrl: entryPointUrl,
    barConfigJson: barConfigJson,
    barConfigFor: barConfigFor,
    pickCopy: pickCopy,
    isSelf: isSelf,
    mayCall: mayCall,
    isCustomModule: isCustomModule,
    barEntryJson: barEntryJson,
    entryPosition: entryPosition,
    entryPlace: entryPlace,
    iconArea: iconArea,
    dropArea: dropArea,
    samePlace: samePlace,
    entryEnvironment: entryEnvironment,
    noticeName: noticeName
  }
}
