#!/bin/sh
# Kill the qs instance of this repo root; the run-shell.sh loop restarts it.
# Usage: restart-shell.sh [--root PATH]
set -eu

script_dir=$(cd -P "$(dirname -- "$0")" && pwd -P)
root="$script_dir/.."

while [ $# -gt 0 ]; do
	case "$1" in
	--root)
		[ $# -ge 2 ] || { echo "restart-shell: --root needs a path" >&2; exit 1; }
		root=$2
		shift 2
		;;
	*)
		echo "usage: restart-shell.sh [--root PATH]" >&2
		exit 1
		;;
	esac
done

root=$(cd -P "$root" 2>/dev/null && pwd -P) || {
	echo "restart-shell: root not found" >&2
	exit 1
}
roothash=$(printf '%s' "$root" | sha256sum | cut -c1-12)

if [ -z "${XDG_RUNTIME_DIR:-}" ]; then
	echo "restart-shell: XDG_RUNTIME_DIR is not set" >&2
	exit 1
fi
runtime="$XDG_RUNTIME_DIR/hyprqs/${HYPRLAND_INSTANCE_SIGNATURE:-default}"
mkdir -p "$runtime"

qs=${QS_BIN:-qs}
path="$root/quickshell/shell.qml"

# -a: without it qs only lists instances of the default config.
list=$("$qs" list -a -j 2>/dev/null) || list=""

if command -v jq >/dev/null 2>&1; then
	pids=$(printf '%s' "$list" | jq -r --arg p "$path" \
		'.[]? | select(.config_path == $p) | .pid' 2>/dev/null) || pids=""
else
	# Fallback: join all lines, one object per line, then pull config_path and pid.
	pids=$(printf '%s' "$list" | tr '\n\r' '  ' | tr '{' '\n' | awk -v p="$path" '
		{
			cp = $0
			if (!sub(/.*"config_path"[[:space:]]*:[[:space:]]*"/, "", cp)) next
			sub(/".*/, "", cp)
			if (cp != p) next
			pid = $0
			if (!sub(/.*"pid"[[:space:]]*:[[:space:]]*/, "", pid)) next
			sub(/[^0-9].*/, "", pid)
			if (pid != "") print pid
		}')
fi

# A nested session must only kill its own instance, not the one of the outer session.
if [ "${HYPRQS_NESTED:-}" = 1 ]; then
	sig=${HYPRLAND_INSTANCE_SIGNATURE:-}
	own=""
	if [ -n "$sig" ]; then
		for pid in $pids; do
			# environ is NUL separated; unreadable entries are skipped.
			if grep -qzxF -e "HYPRLAND_INSTANCE_SIGNATURE=$sig" "/proc/$pid/environ" 2>/dev/null; then
				own="$own $pid"
			fi
		done
	fi
	pids=${own# }
fi

if [ -z "$pids" ]; then
	echo "restart-shell: no running instance for $path (root hash $roothash)" >&2
	exit 1
fi

for pid in $pids; do
	"$qs" kill --pid "$pid"
done
