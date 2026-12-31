import QtQuick

// Loads the panel or overlay of a hosted plugin for FolderService.qml. It has
// a file of its own, which holds nothing else, because a panel can use every
// name of the file its loader is written in.
Loader {
  active: false
  asynchronous: true
}
