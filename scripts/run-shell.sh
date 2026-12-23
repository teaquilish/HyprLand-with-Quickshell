#!/bin/sh
# Supervise one Quickshell instance per repo root.
# Usage: run-shell.sh [--root PATH] [--dev]
set -eu

script_dir=$(cd -P "$(dirname -- "$0")" && pwd -P)
root="$script_dir/.."
dev=0

while [ $# -gt 0 ]; do
	case "$1" in
	--root)
		[ $# -ge 2 ] || { echo "run-shell: --root needs a path" >&2; exit 1; }
		root=$2
		shift 2
		;;
	--dev)
		dev=1
		shift
		;;
	*)
		echo "usage: run-shell.sh [--root PATH] [--dev]" >&2
		exit 1
		;;
	esac
done

# Real path only: the Quickshell shell id depends on the launch path.
root=$(cd -P "$root" 2>/dev/null && pwd -P) || {
	echo "run-shell: root not found" >&2
	exit 1
}
roothash=$(printf '%s' "$root" | sha256sum | cut -c1-12)

if [ -z "${XDG_RUNTIME_DIR:-}" ]; then
	echo "run-shell: XDG_RUNTIME_DIR is not set" >&2
	exit 1
fi
runtime="$XDG_RUNTIME_DIR/hyprqs/${HYPRLAND_INSTANCE_SIGNATURE:-default}"
mkdir -p "$runtime"
lock="$runtime/run-shell-$roothash.lock"
stop="$runtime/stop-$roothash"

exec 9>"$lock"
flock -n 9 || exit 0

if [ "$dev" -eq 1 ]; then
	unset QS_DISABLE_FILE_WATCHER
else
	QS_DISABLE_FILE_WATCHER=1
	export QS_DISABLE_FILE_WATCHER
fi

qs=${QS_BIN:-qs}
delay=${HYPRQS_RESTART_DELAY:-1}
window=60
max_restarts=5
stamps=""

while :; do
	# fd 9 is closed for every child so only this loop holds the lock.
	"$qs" -p "$root/quickshell/shell.qml" 9>&- || true

	[ -e "$stop" ] && exit 0

	# stamps holds the times of earlier restarts; the first launch is not one.
	now=$(date +%s 9>&-)
	kept=""
	count=0
	for t in $stamps; do
		if [ $((now - t)) -lt "$window" ]; then
			kept="$kept $t"
			count=$((count + 1))
		fi
	done

	if [ "$count" -gt "$max_restarts" ]; then
		echo "run-shell: more than $max_restarts restarts in ${window}s, giving up" >&2
		# Release the lock first so stable.sh can start a new loop for this root.
		exec 9>&-
		# If the locked marker exists it stays: the compositor keeps the session locked.
		if [ "$dev" -eq 1 ]; then
			if [ "${HYPRQS_NESTED:-}" = 1 ]; then
				# stable.sh finds shells across sessions and could stop the real dev shell.
				echo "run-shell: nested session, skipping stable recovery" >&2
			else
				"$script_dir/stable.sh" || true
			fi
		fi
		if command -v notify-send >/dev/null 2>&1; then
			notify-send "hyprqs" "Shell keeps crashing, supervisor gave up" || true
		fi
		exit 1
	fi

	stamps="$kept $now"
	sleep "$delay" 9>&-
done
