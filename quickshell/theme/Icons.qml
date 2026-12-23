pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import qs.config

// Finds icon SVG files by set and caches their text per set, name and fill.
Singleton {
    id: root

    // Empty until Config is ready, so nothing is resolved against a wrong set.
    readonly property string iconSet: {
        if (!Config.ready)
            return "";
        const v = Config.get("look.iconSet", "phosphor");
        if (typeof v !== "string" || v === "" || v === "." || v === ".." || v.indexOf("/") !== -1)
            return "phosphor";
        return v;
    }

    // Both mutated in place, so a finished read re-evaluates no bindings.
    // key -> { set, paths, urls, userCount }, built once.
    property var _lists: ({})
    // key -> { done, url, svg, index, waiting, name, list }
    property var _cache: ({})
    property var _warned: ({})
    property var _warnedSets: ({})
    // User files are test-decoded once per path, one after another.
    // path -> true or false, and path -> callbacks still waiting.
    property var _verdicts: ({})
    property var _testers: ({})
    property var _queue: []
    property var _job: null
    // The root svg element under any prefix; captures its name.
    readonly property var _rootTag: /<((?:[\w.-]+:)?svg)(?=[\s\/>])(?:[^>"']|"[^"]*"|'[^']*')*>/

    // Identifies what load() would deliver; "" when there is nothing to load.
    function key(name: string, filled: bool): string {
        if (root.iconSet === "" || name === "")
            return "";
        return JSON.stringify([root.iconSet, name, filled]);
    }

    // Candidate URLs in lookup order.
    function url(name: string, filled: bool): var {
        const k = root.key(name, filled);
        return k === "" ? [] : root._list(k, name, filled).urls.slice();
    }

    // URL that loaded, or "" when not loaded (yet).
    function winner(name: string, filled: bool): string {
        const entry = root._cache[root.key(name, filled)];
        return entry ? entry.url : "";
    }

    // Calls callback(svgText, url), with "" for both when no candidate loads.
    // Returns true when it was called before returning.
    function load(name: string, filled: bool, callback: var): bool {
        const k = root.key(name, filled);
        if (k === "") {
            callback("", "");
            return true;
        }
        let entry = root._cache[k];
        if (entry) {
            if (entry.done) {
                callback(entry.svg, entry.url);
                return true;
            }
            entry.waiting.push(callback);
            return false;
        }
        entry = { done: false, url: "", svg: "", index: 0, waiting: [callback], name: name, list: root._list(k, name, filled) };
        root._cache[k] = entry;
        root._read(entry, 0);
        return entry.done;
    }

    // The delivered file did not decode: continue with the next candidate.
    // Ignored unless url is still the winner, so repeated reports do nothing.
    function reject(key: string, url: string): void {
        const entry = root._cache[key];
        if (!entry || !entry.done || url === "" || entry.url !== url)
            return;
        entry.done = false;
        entry.url = "";
        entry.svg = "";
        root._read(entry, entry.index + 1);
    }

    // Drops a callback that is still waiting.
    function cancel(key: string, callback: var): void {
        const entry = root._cache[key];
        if (!entry)
            return;
        const i = entry.waiting.indexOf(callback);
        if (i !== -1)
            entry.waiting.splice(i, 1);
    }

    // Only called with a non-empty key, so never before Config is ready.
    function _list(key: string, name: string, filled: bool): var {
        let list = root._lists[key];
        if (list)
            return list;
        const paths = [];
        let userCount = 0;
        if (name !== "." && name !== ".." && name.indexOf("/") === -1) {
            const file = name + (filled ? "-fill" : "") + ".svg";
            const bundled = Quickshell.shellDir + "/assets/icons/";
            if (Config.userDir !== "") {
                paths.push(Config.userDir + "/icons/" + root.iconSet + "/" + file);
                userCount = 1;
            }
            paths.push(bundled + root.iconSet + "/" + file);
            if (root.iconSet !== "phosphor")
                paths.push(bundled + "phosphor/" + file);
        }
        list = { set: root.iconSet, userCount: userCount, paths: paths, urls: paths.map(p => root._fileUrl(p)) };
        root._lists[key] = list;
        return list;
    }

    function _fileUrl(path: string): string {
        return "file://" + encodeURI(path).replace(/#/g, "%23").replace(/\?/g, "%3F");
    }

    // Every fill and stroke paint becomes currentColor, which Icon replaces.
    function _tintable(svg: string): string {
        const paint = value => {
            const bare = value.replace(/!\s*important\s*$/i, "").trim().toLowerCase();
            if (bare === "none" || bare === "transparent" || bare === "inherit")
                return value;
            return /!\s*important\s*$/i.test(value) ? "currentColor !important" : "currentColor";
        };
        const css = text => text.replace(/\/\*[\s\S]*?\*\//g, " ")
            .replace(/(^|[;{\s])((?:fill|stroke)\s*:\s*)((?:url\((?:"[^"]*"|'[^']*'|[^)"']*)\)|[^;}"'<\]])+)/gi, (m, before, head, value) => before + head + paint(value));
        return svg.replace(/<!--[\s\S]*?-->/g, "")
            .replace(/(\s(?:fill|stroke)\s*=\s*)(?:"([^"]*)"|'([^']*)')/g, (m, head, double, single) => double !== undefined ? head + "\"" + paint(double) + "\"" : head + "'" + paint(single) + "'")
            .replace(/(\sstyle\s*=\s*)(?:"([^"]*)"|'([^']*)')/g, (m, head, double, single) => double !== undefined ? head + "\"" + css(double) + "\"" : head + "'" + css(single) + "'")
            .replace(/(<(?:[\w.-]+:)?style(?=[\s>])[^>]*>)([\s\S]*?)(<\/(?:[\w.-]+:)?style\s*>)/g, (m, open, body, close) => open + css(body) + close)
            .replace(root._rootTag, (tag, element) => /\sfill\s*=|[;"'\s]fill\s*:/i.test(tag) ? tag : "<" + element + " fill=\"currentColor\"" + tag.slice(element.length + 1));
    }

    // Calls done(true) when the user file at path decodes. Qt logs one line
    // for a bad file here, and no Icon ever gets it.
    function _test(path: string, svg: string, done: var): void {
        const verdict = root._verdicts[path];
        if (verdict !== undefined) {
            done(verdict);
            return;
        }
        if (root._testers[path]) {
            root._testers[path].push(done);
            return;
        }
        root._testers[path] = [done];
        root._queue.push({ path: path, url: "data:image/svg+xml," + encodeURIComponent(svg) });
        root._startTest();
    }

    function _startTest(): void {
        if (root._job !== null || root._queue.length === 0)
            return;
        root._job = root._queue.shift();
        tester.source = root._job.url;
    }

    function _endTest(): void {
        const job = root._job;
        if (job === null || (tester.status !== Image.Ready && tester.status !== Image.Error))
            return;
        const ok = tester.status === Image.Ready;
        // Cleared so that an identical next file changes the status again.
        tester.source = "";
        root._job = null;
        root._verdicts[job.path] = ok;
        const waiting = root._testers[job.path];
        delete root._testers[job.path];
        waiting.forEach(done => done(ok));
        root._startTest();
    }

    function _read(entry: var, index: int): void {
        if (index >= entry.list.paths.length) {
            if (!root._warned[" " + entry.name]) {
                root._warned[" " + entry.name] = true;
                console.warn("Icons: no icon file loads for:", entry.name);
            }
            root._finish(entry, index, "");
            return;
        }
        const path = entry.list.paths[index];
        const user = index < entry.list.userCount;
        if (user && root._verdicts[path] === false) {
            root._read(entry, index + 1);
            return;
        }
        reader.createObject(root, {
            done: text => {
                // An empty or non-SVG file counts as failed.
                if (!root._rootTag.test(text)) {
                    root._read(entry, index + 1);
                    return;
                }
                const svg = root._tintable(text);
                if (!user) {
                    root._finish(entry, index, svg);
                    return;
                }
                root._test(path, svg, ok => {
                    if (ok)
                        root._finish(entry, index, svg);
                    else
                        root._read(entry, index + 1);
                });
            },
            path: path
        });
    }

    function _finish(entry: var, index: int, svg: string): void {
        entry.done = true;
        entry.index = index;
        entry.url = entry.list.urls[index] || "";
        entry.svg = svg;
        // The last candidate of another set is the bundled phosphor file.
        const set = entry.list.set;
        if (svg !== "" && set !== "phosphor" && index === entry.list.paths.length - 1 && !root._warnedSets[" " + set]) {
            root._warnedSets[" " + set] = true;
            console.warn("Icons: set is missing or incomplete, using phosphor:", set);
        }
        while (entry.waiting.length > 0)
            entry.waiting.shift()(entry.svg, entry.url);
    }

    Image {
        id: tester

        cache: false
        sourceSize: Qt.size(Tokens.icon.md, Tokens.icon.md)
        onStatusChanged: {
            if (status === Image.Ready || status === Image.Error)
                Qt.callLater(root._endTest);
        }
    }

    Component {
        id: reader

        FileView {
            id: view

            property var done

            printErrors: false
            onLoaded: {
                view.done(view.text());
                view.destroy();
            }
            onLoadFailed: {
                view.done("");
                view.destroy();
            }
        }
    }
}
