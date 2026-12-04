pragma Singleton

import Quickshell

// One open popup at a time. Widgets register their popup name; open and
// toggle for unknown names are silent no-ops so bar buttons may call early.
Singleton {
    id: root

    property string current: ""
    property string arg: ""

    // Registered names (used as a set).
    property var _names: ({})

    signal lockRequested()

    function register(name: string): void {
        root._names[name] = true;
    }

    function open(name, arg = "") {
        if (root._names[name] !== true) {
            console.debug("Popups: ignoring open of unregistered popup", name);
            return;
        }
        root.arg = arg ?? "";
        root.current = name;
    }

    function close(): void {
        root.current = "";
        root.arg = "";
    }

    function toggle(name, arg = "") {
        const a = arg ?? "";
        if (root.current === name && root.current !== "") {
            if (root.arg === a)
                root.close();
            else
                root.arg = a;
            return;
        }
        root.open(name, a);
    }
}
