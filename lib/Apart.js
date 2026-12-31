.pragma library

// Makes the parts of a hosted plugin outside of Bar Folder's own files. A
// component made in a QML file looks up there what it does not define itself,
// and a plugin would find the services and the tiles of all the others. One
// made here has no such file around it.

function component(url, mode) {
  return Qt.createComponent(url, mode)
}
