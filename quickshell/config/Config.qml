pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

// Merged settings: config/defaults.json with the sparse user config.json on
// top. set() writes only the user's own keys back; defaults are never copied.
Singleton {
    id: root

    // Merged object. Replaced as a whole on every change so bindings update.
    property var data: ({})
    property bool ready: false

    readonly property string defaultsPath: Quickshell.shellDir + "/../config/defaults.json"
    // $XDG_CONFIG_HOME, else $HOME/.config; empty when neither is set.
    readonly property string _configBase: {
        const xdg = Quickshell.env("XDG_CONFIG_HOME");
        const home = Quickshell.env("HOME");
        if (typeof xdg === "string" && xdg !== "")
            return xdg;
        if (typeof home === "string" && home !== "")
            return home + "/.config";
        return "";
    }
    readonly property string userDir: _configBase === "" ? "" : _configBase + "/hyprqs"
    readonly property string userPath: userDir === "" ? "" : userDir + "/config.json"

    property var _defaults: ({})
    property var _user: ({})
    property bool _defaultsDone: false
    property bool _userDone: false
    // "ok", "missing", "malformed" or "unreadable". The last two block writes
    // so a file we could not use is never overwritten.
    property string _userState: "missing"
    // Text last read from or written to the user file; a change event that
    // yields this text again (our own write) is ignored.
    property var _userText: null
    property string _savingText: ""
    property var _queue: []
    property bool _dirExists: false
    // True inside a flush or a user file load handler: set() only queues then,
    // because FileView must not be given new work from its own load signals.
    property bool _busy: false

    // Runs once at load (dependency-free binding). With neither XDG_CONFIG_HOME
    // nor HOME there is no user file to read or write: warn once, skip all
    // user file I/O, and count the user side as done so ready still arrives.
    property bool _startup: {
        if (root._configBase === "") {
            console.warn("Config: XDG_CONFIG_HOME and HOME are unset, user config disabled");
            root._userDone = true;
        }
        return true;
    }

    function get(path: string, fallback: var): var {
        let v = root.data;
        const parts = path.split(".");
        for (let i = 0; i < parts.length; i++) {
            if (v === null || typeof v !== "object")
                return fallback;
            v = v[parts[i]];
        }
        return (v === undefined || v === null) ? fallback : v;
    }

    function set(path: string, value: var): void {
        root._queue.push({ path: path, value: value });
        root._flush();
    }

    function _isObject(v: var): bool {
        return v !== null && typeof v === "object" && !Array.isArray(v);
    }

    function _clone(v: var): var {
        return (v === null || typeof v !== "object") ? v : JSON.parse(JSON.stringify(v));
    }

    // User over defaults: objects merge, arrays and scalars replace.
    function _merge(base: var, over: var): var {
        const out = {};
        for (const k in base)
            out[k] = root._clone(base[k]);
        for (const k in over) {
            if (root._isObject(over[k]) && root._isObject(out[k]))
                out[k] = root._merge(out[k], over[k]);
            else
                out[k] = root._clone(over[k]);
        }
        return out;
    }

    function _remerge(): void {
        root.data = root._merge(root._defaults, root._user);
    }

    function _checkReady(): void {
        if (root.ready || !root._defaultsDone || !root._userDone)
            return;
        root._remerge();
        root.ready = true;
        root._flush();
    }

    function _flush(): void {
        if (!root.ready || root._busy)
            return;
        root._busy = true;
        while (root._queue.length > 0)
            root._applyQueue();
        root._busy = false;
    }

    // Changes are applied only to what is on disk right now: a change event may
    // not have arrived yet. The reads block, which is short for a small file
    // and happens only on set().
    function _applyQueue(): void {
        if (root.userPath !== "") {
            userFile.waitForJob(); // finish a save still in flight
            root._probeDir();
            userFile.reload();
            userFile.waitForJob();
        }
        const q = root._queue;
        root._queue = [];
        // D0165: while the user file is malformed or unreadable, decline the
        // call, change neither memory nor disk, and do not keep it for later.
        if (root._userState === "malformed" || root._userState === "unreadable") {
            console.warn("Config: user config needs repair, change not applied:", root.userPath);
            return;
        }
        for (let i = 0; i < q.length; i++) {
            const parts = q[i].path.split(".");
            let o = root._user;
            for (let j = 0; j < parts.length - 1; j++) {
                if (!root._isObject(o[parts[j]]))
                    o[parts[j]] = {};
                o = o[parts[j]];
            }
            o[parts[parts.length - 1]] = root._clone(q[i].value);
        }
        root._write();
        root._remerge();
    }

    // A new file is written only into an existing directory (install creates
    // it); FileView would create the directory otherwise.
    function _probeDir(): void {
        root._dirExists = false;
        dirProbe.reload();
        dirProbe.waitForJob();
    }

    function _write(): void {
        // No config dir (env unset): the value stays in memory only; the
        // startup warning already said user config is disabled.
        if (root.userPath === "")
            return;
        if (root._userState !== "ok" && !root._dirExists) {
            console.warn("Config: user config dir missing, change kept in memory only:", root.userDir);
            return;
        }
        root._savingText = JSON.stringify(root._user, null, 2);
        userFile.setText(root._savingText);
    }

    // Returns false when the text is unchanged.
    function _readUser(text: string): bool {
        // Same text again: our own write, or a repeat event for one edit.
        if (text === root._userText)
            return false;
        root._userText = text;
        // An empty file is malformed (D0165): no overrides, one warning per
        // load. A missing file takes the onLoadFailed path instead.
        let parsed = null;
        try {
            parsed = JSON.parse(text);
        } catch (e) {
            parsed = null;
        }
        if (root._isObject(parsed)) {
            root._user = parsed;
            root._userState = "ok";
        } else {
            console.warn("Config: malformed user config, using defaults:", root.userPath);
            root._user = {};
            root._userState = "malformed";
        }
        return true;
    }

    function _userSettled(changed: bool): void {
        const nested = root._busy;
        root._busy = true;
        if (!root._userDone) {
            root._userDone = true;
            root._checkReady();
        } else if (changed) {
            root._remerge();
        }
        root._busy = nested;
        // Run calls queued meanwhile once FileView has left its signal.
        if (!nested && root._queue.length > 0)
            Qt.callLater(root._flush);
    }

    FileView {
        id: defaultsFile

        path: root.defaultsPath

        onLoaded: {
            let parsed = null;
            try {
                parsed = JSON.parse(text());
            } catch (e) {
                parsed = null;
            }
            if (root._isObject(parsed))
                root._defaults = parsed;
            else
                console.warn("Config: malformed defaults file:", root.defaultsPath);
            root._defaultsDone = true;
            root._checkReady();
        }
        onLoadFailed: {
            root._defaultsDone = true;
            root._checkReady();
        }
    }

    FileView {
        id: userFile

        path: root.userPath
        watchChanges: true
        atomicWrites: true
        printErrors: false

        onFileChanged: {
            // A read is not started while a save is still marked in flight.
            waitForJob();
            reload();
        }
        onLoaded: {
            root._userSettled(root._readUser(text()));
        }
        onLoadFailed: error => {
            const missing = error === FileViewError.FileNotFound;
            const changed = root._userText !== null || root._userState !== (missing ? "missing" : "unreadable");
            // Unchanged keeps _user: it may hold values that exist only in memory.
            if (changed) {
                if (!missing)
                    console.warn("Config: cannot read user config, using defaults:", root.userPath, FileViewError.toString(error));
                root._user = {};
                root._userText = null;
                root._userState = missing ? "missing" : "unreadable";
            }
            root._userSettled(changed);
        }
        onSaved: {
            root._userText = root._savingText;
            root._userState = "ok";
        }
        onSaveFailed: error => {
            console.warn("Config: cannot save user config:", root.userPath, FileViewError.toString(error));
        }
    }

    // Reading the user dir only tells whether it exists (a directory fails with
    // NotAFile, a missing one with FileNotFound). Its watch catches a dir and
    // file created after startup, which the user file watch misses.
    FileView {
        id: dirProbe

        path: root.userDir
        watchChanges: true
        printErrors: false

        onFileChanged: {
            waitForJob();
            reload();
            waitForJob();
            userFile.waitForJob();
            userFile.reload();
        }
        onLoadFailed: error => root._dirExists = error === FileViewError.NotAFile
    }
}
