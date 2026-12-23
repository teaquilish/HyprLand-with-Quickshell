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
nl='
'
# Written by the user: how to start their own (not hyprqs) shell again.
restore="${XDG_CONFIG_HOME:-$HOME/.config}/hyprqs/restore-shell"

stable_root=""
if [ -d "$HOME/.local/share/hyprqs/stable" ]; then
	stable_root=$(cd -P "$HOME/.local/share/hyprqs/stable" && pwd -P)
fi

# Set when the dev checkout is also the stable checkout.
same_root=""
[ "$stable_root" != "$root" ] || same_root=$root

roothash() {
	printf '%s' "$1" | sha256sum | cut -c1-12
}

run() {
	if [ "$dry" -eq 1 ]; then
		printf '%s\n' "dry-run: $*"
	else
		"$@"
	fi
}

# Run a command detached from this script, its terminal and its session.
spawn() {
	if [ "$dry" -eq 1 ]; then
		printf '%s\n' "dry-run: start $* (daemonized)"
	elif command -v setsid >/dev/null 2>&1; then
		setsid -f "$@" </dev/null >/dev/null 2>&1
	else
		(nohup "$@" </dev/null >/dev/null 2>&1 &)
	fi
}

# Sets $list; fails if qs did not say what is running.
query_list() {
	# -a: without it qs only lists instances of the default config.
	list=$("$qs" list -a -j </dev/null 2>/dev/null) || { list=""; return 1; }
	t=${list#"${list%%[![:space:]]*}"}
	t=${t%"${t##*[![:space:]]}"}
	[ "$t" != "No running instances." ] || return 0
	if [ "$have_jq" -eq 1 ]; then
		printf '%s' "$t" | jq -e -s 'length == 1 and (.[0] | type == "array")' >/dev/null 2>&1
	else
		case $t in
		"["*"]") return 0 ;;
		*) return 1 ;;
		esac
	fi
}

# Pids in $list with this config path, from qs list metadata only.
pids_in() {
	if [ "$have_jq" -eq 1 ]; then
		printf '%s' "$list" | jq -r --arg p "$1" \
			'.[]? | select(.config_path == $p) | .pid' 2>/dev/null || true
	else
		# Fallback: join all lines, one object per line, then pull config_path and pid.
		# Assumes flat objects; a path containing { is split apart and skipped (fail safe).
		printf '%s' "$list" | tr '\n\r' '  ' | tr '{' '\n' | HYPRQS_PATH="$1" awk '
			BEGIN { p = ENVIRON["HYPRQS_PATH"] }
			{
				cp = $0
				if (!sub(/.*"config_path"[[:space:]]*:[[:space:]]*"/, "", cp)) next
				# JSON string up to the first unescaped quote. Only \\, \" and \/ are
				# decoded; any other escape (\uXXXX, \t, ...) or a control char marks
				# the entry bad so it is skipped, never acted on with a wrong path.
				s = ""
				bad = 0
				closed = 0
				for (i = 1; i <= length(cp); i++) {
					c = substr(cp, i, 1)
					if (c == "\"") { closed = 1; break }
					if (c == "\\") {
						i++
						c = substr(cp, i, 1)
						if (c != "\\" && c != "\"" && c != "/") { bad = 1; break }
					}
					s = s c
				}
				# No closing quote: the path was cut at a { and must not be used.
				if (s ~ /[[:cntrl:]]/ || !closed) bad = 1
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

pids_of() {
	query_list || true
	pids_in "$1"
}

kill_path() {
	for pid in $(pids_of "$1"); do
		printf '%s\n' "stable: stopping $1 (pid $pid)"
		run "$qs" kill --pid "$pid" || printf '%s\n' "stable: could not stop pid $pid" >&2
	done
}

# Dev stop flag first, so the dev run-shell loop exits instead of restarting.
stop_dev() {
	run touch "$runtime/stop-$(roothash "$root")"
	kill_path "$dev_path"
}

# Quote a path for a copyable command line, only where needed.
shq() {
	case "$1" in
	*[!A-Za-z0-9_./-]*) printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")" ;;
	*) printf '%s' "$1" ;;
	esac
}
# $1: config path of a shell that could not be restored.
by_hand() {
	printf '%s\n' "stable: not restored: $1; start it by hand with: $(shq "$qs") -p $(shq "$1") -d" >&2
}
restore_usable() {
	# Errors of sh -n can quote the file, so they are dropped.
	[ -f "$restore" ] && [ -r "$restore" ] && [ -s "$restore" ] && sh -n "$restore" >/dev/null 2>&1
}
not_restored() {
	printf '%s\n' "stable: not restored: $1; check the command in $restore" >&2
}
launchable() {
	[ -x "$1/scripts/run-shell.sh" ] && sh -n "$1/scripts/run-shell.sh"
}
# run-shell.sh opens its lock for writing.
lock_usable() {
	[ ! -e "$1" ] || { [ -f "$1" ] && [ -w "$1" ]; }
}
# Bring back a hyprqs root under its run-shell.sh supervisor.
# Sets launched=1 only when a new supervisor was started.
start_root() {
	r=$1
	launched=0
	h=$(roothash "$r")
	lock="$runtime/run-shell-$h.lock"
	if [ "$dry" -eq 1 ]; then
		printf '%s\n' "dry-run: wait up to 5 s for $lock, remove $runtime/stop-$h"
		if ! launchable "$r"; then
			printf '%s\n' "stable: could not start $r" >&2
			return 1
		fi
		printf '%s\n' "dry-run: start sh $r/scripts/run-shell.sh --root $r (daemonized)"
		launched=1
		return 0
	fi
	# Bounded wait for the old loop to release its lock (flock blocks, no polling).
	# Exit code 75 means the wait timed out; anything else is an error.
	held=0
	if ! lock_usable "$lock"; then
		held=1
	elif [ -e "$lock" ]; then
		flock -E 75 -w 5 "$lock" true </dev/null 2>/dev/null || held=$?
	fi
	if [ "$held" -ne 0 ] && [ "$held" -ne 75 ]; then
		printf '%s\n' "stable: cannot use lock $lock; $r not started" >&2
		return 1
	fi
	if [ "$held" -eq 75 ]; then
		# Loop still alive: without the stop flag it restarts the shell itself.
		rm -f "$runtime/stop-$h" || return 1
		if [ "$r" = "$same_root" ]; then
			printf '%s\n' "stable: run-shell loop for $r still running after 5 s, it restarts the shell; still in dev mode" >&2
			exit 1
		fi
		printf '%s\n' "stable: run-shell loop for $r still running, it restarts the shell"
		return 0
	fi
	# Callers use this function in OR-lists, where set -e is off.
	rm -f "$runtime/stop-$h" || return 1
	# The detached start does not report a broken script, so check it first.
	if ! launchable "$r" || ! spawn sh "$r/scripts/run-shell.sh" --root "$r"; then
		printf '%s\n' "stable: could not start $r" >&2
		return 1
	fi
	launched=1
	printf '%s\n' "stable: started $r"
}

# True if any path in $foreign is in $list.
foreign_listed() {
	while IFS= read -r p; do
		[ -n "$p" ] || continue
		[ -z "$(pids_in "$p")" ] || return 0
	done <<EOF
$foreign
EOF
	return 1
}

# Bring back the foreign shells in $foreign; sets started=1 if one is back.
restore_foreign() {
	if ! query_list; then
		while IFS= read -r p; do
			[ -z "$p" ] || printf '%s\n' "stable: not restored: $p; the running shells could not be listed, restore file not run: $restore" >&2
		done <<EOF
$foreign
EOF
		return 0
	fi
	running=0
	missing=""
	while IFS= read -r p; do
		[ -n "$p" ] || continue
		if [ -n "$(pids_in "$p")" ]; then
			running=1
			printf '%s\n' "already running: $p"
		else
			missing="$missing$p$nl"
		fi
	done <<EOF
$foreign
EOF
	if [ "$running" -eq 1 ]; then
		# The restore command could double the running ones.
		started=1
	elif restore_usable && spawn sh "$restore"; then
		if [ "$dry" -eq 1 ]; then
			started=1
			return 0
		fi
		# Clock deadline, so slow queries do not stretch the wait.
		deadline=$(($(date +%s) + 10))
		while [ "$(date +%s)" -lt "$deadline" ]; do
			sleep 1
			if query_list && foreign_listed; then
				started=1
				printf '%s\n' "stable: restored with $restore"
				# Only those still not listed get reported below.
				missing=""
				while IFS= read -r p; do
					[ -z "$p" ] || [ -n "$(pids_in "$p")" ] || missing="$missing$p$nl"
				done <<EOF
$foreign
EOF
				break
			fi
		done
	fi
	while IFS= read -r p; do
		[ -z "$p" ] || not_restored "$p"
	done <<EOF
$missing
EOF
}

if [ "$restart" -eq 1 ]; then
	if [ -z "$stable_root" ]; then
		printf '%s\n' "stable: no stable checkout at \$HOME/.local/share/hyprqs/stable" >&2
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
	printf '%s\n' "stable: cannot read $record; dev shell left running, record kept" >&2
	printf '%s\n' "stable: to fall back to the stable checkout, remove $record and run stable.sh again" >&2
	exit 1
}
# True only for one object with an empty instances array, never for a record
# that merely yields no rows.
empty_record() {
	if [ "$have_jq" -eq 1 ]; then
		jq -e -s 'length == 1 and (.[0] | type == "object" and .instances == [])' \
			"$record" >/dev/null 2>&1
	else
		awk '
			{ s = s $0 "\n" }
			END {
				w = "[ \t\r\n]*"
				exit !(s ~ ("^" w "[{]" w "\"instances\"" w ":" w "[[]" w "[]]" w "[}]" w "$"))
			}' "$record"
	fi
}

# True only for a complete nonempty record; without jq, only in the writer's form.
valid_record() {
	if [ "$have_jq" -eq 1 ]; then
		jq -e -s 'length == 1 and (.[0] | type == "object" and (.instances | type == "array")
			and all(.instances[]; type == "object"
				and (.path | type == "string" and . != "")
				and (.pid | type == "number" and . > 0 and . == floor)
				and (.root | type == "string" or . == null)
				and all(.path, (.root // ""); explode | all(. >= 32 and . != 127))))' "$record" >/dev/null 2>&1
	else
		awk '
			NR == 1 { if ($0 != "{\"instances\":[") bad = 1; next }
			closed { bad = 1; next }
			$0 == "]}" { if (!n || comma) bad = 1; closed = 1; next }
			{
				if ($0 !~ /^[{]"path":"([^"\\[:cntrl:]]|\\["\\])+","pid":[1-9][0-9]*,"root":("([^"\\[:cntrl:]]|\\["\\])*"|null)[}],?$/) bad = 1
				if (n && !comma) bad = 1
				comma = /,$/
				n++
			}
			END { exit !(closed && !bad) }' "$record"
	fi
}

# A missing record and a valid empty one both leave entries empty.
entries=""
if [ -e "$record" ]; then
	[ -r "$record" ] || bad_record
	if ! empty_record; then
		valid_record || bad_record
		entries=$(read_record) || bad_record
		want=$(grep -o '{"path":' "$record" | wc -l) || bad_record
		got=$(printf '%s\n' "$entries" | grep -c . || true)
		[ "$got" -gt 0 ] && [ "$want" -eq "$got" ] || bad_record
	fi
fi

# Recorded shells that are not hyprqs (no root), one path per line.
foreign=""
while IFS="$tab" read -r path r; do
	if [ -n "$path" ] && [ -z "$r" ]; then
		foreign="$foreign$path$nl"
	fi
done <<EOF
$entries
EOF

if [ -z "$entries" ] && [ -z "$stable_root" ]; then
	printf '%s\n' "stable: nothing suspended and no stable checkout at \$HOME/.local/share/hyprqs/stable; dev shell left running" >&2
	exit 1
fi
# The stable checkout must be startable before dev is stopped.
if { [ -n "$same_root" ] || [ -z "$entries" ]; } && ! launchable "$stable_root"; then
	printf '%s\n' "stable: $stable_root/scripts/run-shell.sh is not executable or has a syntax error; dev shell left running" >&2
	exit 1
fi
if [ -n "$same_root" ] || [ -z "$entries" ]; then
	h=$(roothash "$stable_root")
	if [ -d "$runtime/stop-$h" ] || { [ -e "$runtime" ] && [ ! -w "$runtime" ]; } || ! lock_usable "$runtime/run-shell-$h.lock"; then
		printf '%s\n' "stable: cannot use the stop flag or lock of $stable_root in $runtime; dev shell left running" >&2
		exit 1
	fi
fi
if [ -n "$foreign" ] && ! query_list; then
	printf '%s\n' "stable: cannot list the running shells; dev shell left running, record kept" >&2
	exit 1
fi
if [ -n "$foreign" ] && ! restore_usable && ! foreign_listed; then
	while IFS= read -r path; do
		[ -z "$path" ] || printf 'stable: not a hyprqs shell: %s; restore file: %s; put the command that starts this shell in that file\n' "$path" "$restore" >&2
	done <<EOF
$foreign
EOF
	exit 1
fi
[ "$dry" -eq 1 ] || mkdir -p "$runtime"

# Remove the dev stop flag on INT, TERM or early exit.
flag=""
cleanup_flag() {
	[ -z "$flag" ] || rm -f "$flag"
}

if [ -n "$same_root" ]; then
	# Dev and stable are one checkout: restart it without --dev, before any restore.
	if [ "$dry" -eq 0 ]; then
		flag="$runtime/stop-$(roothash "$root")"
		trap cleanup_flag EXIT
		trap 'exit 130' INT
		trap 'exit 143' TERM
	fi
	stop_dev
	start_root "$same_root" || {
		by_hand "$same_root/quickshell/shell.qml"
		exit 1
	}
	flag=""
else
	stop_dev
fi

if [ -z "$entries" ]; then
	[ -n "$same_root" ] || start_root "$stable_root" || {
		by_hand "$stable_root/quickshell/shell.qml"
		exit 1
	}
	if [ -e "$record" ] && [ "$launched" -eq 1 ]; then
		run rm -f "$record"
	fi
	exit 0
fi
# The record goes if at least one shell is back (a restarted stable root counts).
started=0
[ -z "$same_root" ] || started=1
while IFS="$tab" read -r path r; do
	[ -n "$path" ] && [ -n "$r" ] || continue
	if [ "$path" = "$r/quickshell/shell.qml" ] && [ -f "$r/scripts/run-shell.sh" ]; then
		[ "$r" != "$same_root" ] || continue
		if start_root "$r"; then
			started=1
		else
			by_hand "$path"
		fi
	elif ! run rm -f "$runtime/stop-$(roothash "$r")"; then
		by_hand "$path"
	else
		printf '%s\n' "stable: relaunching $path"
		if run "$qs" -p "$path" -d </dev/null; then
			started=1
		else
			by_hand "$path"
		fi
	fi
done <<EOF
$entries
EOF
[ -z "$foreign" ] || restore_foreign
if [ "$started" -eq 0 ]; then
	printf '%s\n' "stable: no shell could be started; record kept: $record" >&2
	exit 1
fi
run rm -f "$record"
