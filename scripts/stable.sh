#!/bin/sh
# Stop the dev shell and bring back the shells dev.sh suspended (or the stable checkout).
# Usage: stable.sh [--restart] [--dry-run]
#   --restart  kill the stable qs pid; its run-shell.sh loop restarts it
set -eu

script_dir=$(cd -P "$(dirname -- "$0")" && pwd -P)
dry=0
restart=0

while [ $# -gt 0 ]; do
	case "$1" in
	--dry-run)
		dry=1
		shift
		;;
	--restart)
		restart=1
		shift
		;;
	*)
		echo "usage: stable.sh [--restart] [--dry-run]" >&2
		exit 1
		;;
	esac
done

root=$(cd -P "$script_dir/.." && pwd -P)
dev_path="$root/quickshell/shell.qml"

if [ -z "${XDG_RUNTIME_DIR:-}" ]; then
	echo "stable: XDG_RUNTIME_DIR is not set" >&2
	exit 1
fi
runtime="$XDG_RUNTIME_DIR/hyprqs/${HYPRLAND_INSTANCE_SIGNATURE:-default}"
record="$runtime/suspended.json"
qs=${QS_BIN:-qs}
tab=$(printf '\t')
have_jq=0
command -v jq >/dev/null 2>&1 && have_jq=1

stable_root=""
if [ -d "$HOME/.local/share/hyprqs/stable" ]; then
	stable_root=$(cd -P "$HOME/.local/share/hyprqs/stable" && pwd -P)
fi

roothash() {
	printf '%s' "$1" | sha256sum | cut -c1-12
}

run() {
	if [ "$dry" -eq 1 ]; then
		echo "dry-run: $*"
	else
		"$@"
	fi
}

# Run a command detached from this script, its terminal and its session.
spawn() {
	if [ "$dry" -eq 1 ]; then
		echo "dry-run: start $* (daemonized)"
	elif command -v setsid >/dev/null 2>&1; then
		setsid -f "$@" </dev/null >/dev/null 2>&1
	else
		(nohup "$@" </dev/null >/dev/null 2>&1 &)
	fi
}

# Pids of running instances with this config path, from qs list metadata only.
pids_of() {
	# -a: without it qs only lists instances of the default config.
	list=$("$qs" list -a -j 2>/dev/null) || list=""
	if [ "$have_jq" -eq 1 ]; then
		printf '%s' "$list" | jq -r --arg p "$1" \
			'.[]? | select(.config_path == $p) | .pid' 2>/dev/null || true
	else
		# Fallback: join all lines, one object per line, then pull config_path and pid.
		# Assumes flat objects; a path containing { is split apart and skipped (fail safe).
		printf '%s' "$list" | tr '\n\r' '  ' | tr '{' '\n' | awk -v p="$1" '
			{
				cp = $0
				if (!sub(/.*"config_path"[[:space:]]*:[[:space:]]*"/, "", cp)) next
				# JSON string up to the first unescaped quote. Only \\, \" and \/ are
				# decoded; any other escape (\uXXXX, \t, ...) or a control char marks
				# the entry bad so it is skipped, never acted on with a wrong path.
				s = ""
				bad = 0
				for (i = 1; i <= length(cp); i++) {
					c = substr(cp, i, 1)
					if (c == "\"") break
					if (c == "\\") {
						i++
						c = substr(cp, i, 1)
						if (c != "\\" && c != "\"" && c != "/") { bad = 1; break }
					}
					s = s c
				}
				if (s ~ /[[:cntrl:]]/) bad = 1
				if (bad) {
					print "stable: skipping an instance whose path has unsupported escapes" | "cat 1>&2"
					next
				}
				if (s != p) next
				pid = $0
				if (!sub(/.*"pid"[[:space:]]*:[[:space:]]*/, "", pid)) next
				sub(/[^0-9].*/, "", pid)
				if (pid != "") print pid
			}'
	fi
}

kill_path() {
	for pid in $(pids_of "$1"); do
		echo "stable: stopping $1 (pid $pid)"
		run "$qs" kill --pid "$pid" || echo "stable: could not stop pid $pid" >&2
	done
}

# Dev stop flag first, so the dev run-shell loop exits instead of restarting.
stop_dev() {
	run touch "$runtime/stop-$(roothash "$root")"
	kill_path "$dev_path"
}

# Bring back a hyprqs root under its run-shell.sh supervisor.
start_root() {
	r=$1
	h=$(roothash "$r")
	lock="$runtime/run-shell-$h.lock"
	if [ "$dry" -eq 1 ]; then
		echo "dry-run: wait up to 5 s for $lock, remove $runtime/stop-$h"
		echo "dry-run: start $r/scripts/run-shell.sh --root $r (daemonized)"
		return 0
	fi
	# Bounded wait for the old loop to release its lock (flock blocks, no polling).
	if [ -e "$lock" ] && ! flock -w 5 "$lock" true 2>/dev/null; then
		# Loop still alive: without the stop flag it restarts the shell itself.
		rm -f "$runtime/stop-$h"
		echo "stable: run-shell loop for $r still running, it restarts the shell"
		return 0
	fi
	rm -f "$runtime/stop-$h"
	spawn "$r/scripts/run-shell.sh" --root "$r"
	echo "stable: started $r"
}

if [ "$restart" -eq 1 ]; then
	if [ -z "$stable_root" ]; then
		echo "stable: no stable checkout at \$HOME/.local/share/hyprqs/stable" >&2
		exit 1
	fi
	pids=$(pids_of "$stable_root/quickshell/shell.qml")
	if [ -z "$pids" ]; then
		echo "stable: stable shell is not running" >&2
		exit 1
	fi
	for pid in $pids; do
		run "$qs" kill --pid "$pid"
	done
	exit 0
fi

if [ ! -e "$record" ]; then
	if [ -z "$stable_root" ]; then
		echo "stable: nothing suspended and no stable checkout at \$HOME/.local/share/hyprqs/stable; dev shell left running" >&2
		exit 1
	fi
	[ "$dry" -eq 1 ] || mkdir -p "$runtime"
	if [ "$stable_root" != "$root" ]; then
		stop_dev
	fi
	start_root "$stable_root"
	exit 0
fi

# Print "path<TAB>root" per recorded instance; root is empty for non-hyprqs shells.
read_record() {
	if [ "$have_jq" -eq 1 ]; then
		jq -r '.instances[]? | "\(.path)\t\(.root // "")"' "$record"
	else
		# dev.sh writes one instance object per line; \\ goes through a placeholder.
		ph=$(printf '\001')
		sed -n "s/^{\"path\":\"\(.*\)\",\"pid\":[0-9]*,\"root\":\(.*\)}[],]*\$/\1$tab\2/p" "$record" |
			sed "s/${tab}null\$/$tab/; s/$tab\"\(.*\)\"\$/$tab\1/" |
			sed 's/\\\\/'"$ph"'/g; s/\\"/"/g; s/'"$ph"'/\\/g'
	fi
}

# A record that cannot be read in full keeps the user's shells suspended but
# recoverable: stop here, before dev is stopped, and keep suspended.json.
bad_record() {
	echo "stable: cannot read $record; dev shell left running, record kept" >&2
	echo "stable: to fall back to the stable checkout, remove $record and run stable.sh again" >&2
	exit 1
}
[ -r "$record" ] || bad_record
entries=$(read_record) || bad_record
want=$(grep -o '{"path":' "$record" | wc -l) || bad_record
got=$(printf '%s\n' "$entries" | grep -c . || true)
[ "$want" -eq "$got" ] || bad_record

stop_dev

while IFS="$tab" read -r path r; do
	[ -n "$path" ] || continue
	if [ -n "$r" ] && [ "$path" = "$r/quickshell/shell.qml" ] && [ -f "$r/scripts/run-shell.sh" ]; then
		start_root "$r"
	else
		[ -z "$r" ] || run rm -f "$runtime/stop-$(roothash "$r")"
		echo "stable: relaunching $path"
		run "$qs" -p "$path" -d || echo "stable: could not start $path" >&2
	fi
done <<EOF
$entries
EOF

run rm -f "$record"
