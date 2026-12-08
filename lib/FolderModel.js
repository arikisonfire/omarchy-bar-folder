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
//   entry: { values, queued, running, sent, savedAt }
//     values   what the widget saved last; it reads that until it settles
//     queued   `values` are not sent yet
//     running  the save that runs is this tile's
//     sent     the settings of its last save that landed, or null
//     savedAt  when that save landed (ms)

// How long a save that landed waits for shell.json to show it, before the
// widget reads shell.json again.
var SAVE_SETTLE_MS = 5000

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

// The widget under `key` saved `values`. They wait behind the save that
// runs; newer settings of the same tile replace those not sent yet.
function queueSave(queue, key, values) {
  var clean = {}
  if (values && typeof values === "object")
    for (var name in values) if (name !== "id") clean[name] = values[name]
  var next = nextQueue(queue)
  var was = next.entries[key] || null
  next.entries[key] = {
    values: copy(clean) || {}, queued: true, running: !!was && was.running,
    sent: was ? was.sent : null, savedAt: was ? was.savedAt : 0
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
// shell.json holds it, with the settings it holds there: those of the tile's
// last save that landed, else those the folder reads for it.
function nextSave(queue, items, widgetSettings) {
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
    var expected = copy(entry.sent !== null ? entry.sent : settingsFor(items, widgetSettings, key)) || {}
    var job = {
      key: key, id: item.id, from: item.index,
      payload: { tile: item.own ? withId(item.id, expected) : item.id, expected: expected, values: entry.values }
    }
    next.entries[key] = { values: entry.values, queued: false, running: true, sent: entry.sent, savedAt: entry.savedAt }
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
    next.entries[job.key] = { values: entry.values, queued: entry.queued, running: false, sent: job.payload.values, savedAt: now }
  else
    dropEntry(next, job.key)
  return next
}

// Lets go of saves that shell.json shows now, that waited for it longer than
// SAVE_SETTLE_MS, or whose tile has left the folder. The same queue when
// nothing changes.
function settleSaves(queue, items, widgetSettings, now) {
  if (!queue) return queue
  var done = []
  for (var key in queue.entries) {
    var entry = queue.entries[key]
    if (entry.running) continue
    if (!itemFor(items, key)) done.push(key)
    else if (entry.queued) continue
    else if (entry.sent === null || now - entry.savedAt >= SAVE_SETTLE_MS
             || entryJson(settingsFor(items, widgetSettings, key)) === entryJson(entry.sent)) done.push(key)
  }
  if (done.length === 0) return queue
  var next = nextQueue(queue)
  done.forEach(function(key) { dropEntry(next, key) })
  return next
}

// Whether a save that landed still waits for shell.json to show it.
function savesSettling(queue) {
  if (!queue) return false
  for (var key in queue.entries) {
    var entry = queue.entries[key]
    if (!entry.queued && !entry.running && entry.sent !== null) return true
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
    serviceUrl: typeof r.serviceUrl === "string" ? r.serviceUrl : "",
    manifest: isPlainObject(r.manifest) ? r.manifest : null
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
      builtin: r.builtin, serviceUrl: r.serviceUrl, manifest: r.manifest
    })
  })
  return out
}

// One string per hosted widget, sorted, so a reorder changes none of them:
// what the widget is built from. A widget lives as long as its string; a
// tile that comes to resolve to another plugin gets a new widget.
function hostSpecs(list) {
  return (list || []).map(function(tile) {
    return JSON.stringify([tile.key, tile.id, tile.pluginId, tile.url, tile.builtin === true])
  }).sort()
}

if (typeof module !== "undefined") {
  module.exports = {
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
    movedTile: movedTile,
    idSet: idSet,
    resolution: resolution,
    finishRun: finishRun,
    tiles: tiles,
    hostSpecs: hostSpecs
  }
}
