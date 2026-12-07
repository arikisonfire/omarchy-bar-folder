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

// The folder entry after the tile under `key` saved `values` as its inline
// settings: into its own object when it holds them, else into
// widgetSettings[id]. null when the save is dropped: the tile has left the
// folder, the list no longer holds its entry where the folder saw it, or
// nothing would change.
function persistedEntry(folderSettings, items, key, values) {
  var item = itemFor(items, key)
  if (!item) return null
  var current = isPlainObject(folderSettings) ? copy(folderSettings) : {}
  delete current.id
  var entry = copy(current)
  var clean = {}
  if (values && typeof values === "object")
    for (var name in values) if (name !== "id") clean[name] = values[name]
  clean = copy(clean) || {}
  if (item.own) {
    var widgets = listOf(entry.widgets)
    if (item.index >= widgets.length || entryJson(widgets[item.index]) !== entryJson(item.entry)) return null
    var replaced = { id: item.id }
    for (var field in clean) replaced[field] = clean[field]
    widgets[item.index] = replaced
    entry.widgets = widgets
  } else {
    var nested = isPlainObject(entry.widgetSettings) ? entry.widgetSettings : {}
    nested[item.id] = clean
    entry.widgetSettings = nested
  }
  return entryJson(entry) === entryJson(current) ? null : entry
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
    persistedEntry: persistedEntry,
    idSet: idSet,
    resolution: resolution,
    finishRun: finishRun,
    tiles: tiles,
    hostSpecs: hostSpecs
  }
}
