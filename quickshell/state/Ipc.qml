pragma Singleton

import Quickshell
import Quickshell.Io

// IPC entry point for binds and scripts: qs ipc call hyprqs <function> [args].
// Functions need explicit types or IpcHandler does not register them.
Singleton {
    IpcHandler {
        target: "hyprqs"

        function toggle(name: string): void {
            Popups.toggle(name, "");
        }

        function open(name: string): void {
            Popups.open(name, "");
        }

        function close(): void {
            Popups.close();
        }

        function lock(): void {
            Popups.lockRequested();
        }
    }
}
