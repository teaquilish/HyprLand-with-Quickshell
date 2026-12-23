//@ pragma DropExpensiveFonts
import QtQuick
import Quickshell
import qs.config
import qs.state
import qs.theme

ShellRoot {
    // Singletons are created on first reference; these must exist from start.
    readonly property list<QtObject> _foundation: [Config, Tokens, Popups, Ipc]

    // Widget registry: one line per widget, for example
    // Bar {}
    // Launcher {}
}
