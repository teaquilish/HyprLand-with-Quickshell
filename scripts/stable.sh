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
# Holds the time the restore file was last started.
marker="$runtime/restore-started"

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

# Without jq: print "pid<TAB>path" per row of a qs list reply. Fails on anything
# it cannot read in full, and on a path with { or an unsupported escape.
parse_rows() {
	printf '%s' "$1" | awk '
		function ws() { while (substr(s, i, 1) ~ /^[ \t\r\n]$/) i++ }
		function next_char() { ws(); return substr(s, i++, 1) }
		function str(   r, c) {
			if (next_char() != "\"") exit 1
			r = ""
			bad = 0
			while (i <= length(s)) {
				c = substr(s, i++, 1)
				if (c == "\"") return r
				if (c == "\\") {
					c = substr(s, i++, 1)
					if (c != "\\" && c != "\"" && c != "/") bad = 1
				}
				if (c == "{" || c ~ /[[:cntrl:]]/) bad = 1
				r = r c
			}
			exit 1
		}
		{ s = s (NR > 1 ? "\n" : "") $0 }
		END {
			i = 1
			if (next_char() != "[") exit 1
			ws()
			more = 1
			if (substr(s, i, 1) == "]") { i++; more = 0 }
			while (more) {
				if (next_char() != "{") exit 1
				path = ""
				pid = ""
				do {
					k = str()
					if (bad) exit 1
					if (next_char() != ":") exit 1
					ws()
					if (substr(s, i, 1) == "\"") {
						v = str()
						if (k == "config_path") path = bad ? "" : v
						if (k == "pid") pid = ""
					} else {
						if (!match(substr(s, i), /^(-?[0-9]+(\.[0-9]+)?([eE][+-]?[0-9]+)?|true|false|null)/)) exit 1
						v = substr(s, i, RLENGTH)
						i += RLENGTH
						if (k == "config_path") path = ""
						if (k == "pid") pid = v
					}
					c = next_char()
				} while (c == ",")
				if (c != "}" || path == "" || pid !~ /^[1-9][0-9]*$/) exit 1
				out = out pid "\t" path "\n"
				c = next_char()
				if (c == "]") more = 0
				else if (c != ",") exit 1
			}
			ws()
			if (i <= length(s)) exit 1
			printf "%s", out
		}'
}

# Sets $list (and $rows without jq). Fails if qs did not say what is running or
# any row cannot be read.
query_list() {
	rows=""
	# -a: without it qs only lists instances of the default config.
	list=$("$qs" list -a -j </dev/null 2>/dev/null) || { list=""; return 1; }
	t=${list#"${list%%[![:space:]]*}"}
	t=${t%"${t##*[![:space:]]}"}
	if [ "$t" = "No running instances." ]; then
		list="[]"
		return 0
	fi
	if [ "$have_jq" -eq 1 ]; then
		printf '%s' "$t" | jq -e -s 'length == 1 and (.[0] | type == "array" and all(.[]; type == "object"
			and (.config_path | type == "string" and . != "")
			and (.pid | type == "number" and . > 0 and . == floor)))' >/dev/null 2>&1 || { list=""; return 1; }
	else
		rows=$(parse_rows "$t") || { list=""; rows=""; return 1; }
	fi
}

# Pids in the last good query with this config path.
pids_in() {
	if [ "$have_jq" -eq 1 ]; then
		printf '%s' "$list" | jq -r --arg p "$1" \
			'.[]? | select(.config_path == $p) | .pid' 2>/dev/null || true
	else
		printf '%s\n' "$rows" | HYPRQS_PATH="$1" awk -F '\t' '$2 == ENVIRON["HYPRQS_PATH"] { print $1 }'
	fi
}

# True if pid $1 is in the last good query, or if that cannot be checked:
# only exit code 1 of jq or grep means it is absent.
pid_listed() {
	rc=0
	if [ "$have_jq" -eq 1 ]; then
		printf '%s' "$list" | jq -e --argjson p "$1" 'any(.[]; .pid == $p)' >/dev/null 2>&1 || rc=$?
	else
		printf '%s\n' "$rows" | grep -q "^$1$tab" || rc=$?
	fi
	[ "$rc" -ne 1 ]
}

# Stop one pid. Fails if it is still listed or the list cannot be read.
stop_pid() {
	run "$qs" kill --pid "$1" </dev/null && return 0
	printf '%s\n' "stable: could not stop pid $1" >&2
	query_list || return 1
	! pid_listed "$1"
}

# The dev shell stays: drop its stop flag and restore nothing.
keep_dev() {
	flag_file="$runtime/stop-$(roothash "$root")"
	[ "$dry" -eq 1 ] || rm -f "$flag_file" 2>/dev/null ||
		printf '%s\n' "stable: cannot remove stop flag $flag_file" >&2
	printf '%s\n' "stable: $1; nothing restored" >&2
	exit 1
}

# Dev stop flag first, so the dev run-shell loop exits instead of restarting.
stop_dev() {
	run touch "$runtime/stop-$(roothash "$root")"
	query_list || keep_dev "cannot list the running shells, dev shell not stopped"
	for pid in $(pids_in "$dev_path"); do
		printf '%s\n' "stable: stopping $dev_path (pid $pid)"
		stop_pid "$pid" || keep_dev "dev shell is still running: $dev_path (pid $pid)"
	done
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

# True if the restore file was started less than 60 s ago. Anything that is not
# a plain number counts as old.
restore_recent() {
	[ -f "$marker" ] && [ -r "$marker" ] || return 1
	t=$(cat "$marker" 2>/dev/null) || return 1
	case $t in
	"" | 0* | *[!0-9]*) return 1 ;;
	esac
	[ "${#t}" -le 12 ] || return 1
	age=$(($(date +%s) - t))
	[ "$age" -ge 0 ] && [ "$age" -lt 60 ]
}
write_marker() {
	{ [ ! -e "$marker" ] || [ -f "$marker" ]; } && { date +%s >"$marker"; } 2>/dev/null
}
clear_marker() {
	[ "$dry" -eq 1 ] || rm -f "$marker" 2>/dev/null || true
}
# Wait up to 10 s for a shell in $foreign. If one appears, sets started=1 and
# leaves in $missing those still not listed.
wait_foreign() {
	# Clock deadline, so slow queries do not stretch the wait.
	deadline=$(($(date +%s) + 10))
	while :; do
		sleep 1
		[ "$(date +%s)" -lt "$deadline" ] || return 1
		# A failed query counts as not listed yet.
		query_list && foreign_listed || continue
		clear_marker
		started=1
		printf '%s\n' "stable: restored with $restore"
		missing=""
		while IFS= read -r p; do
			[ -z "$p" ] || [ -n "$(pids_in "$p")" ] || missing="$missing$p$nl"
		done <<EOF
$foreign
EOF
		return 0
	done
}

# Bring back the foreign shells in $foreign; sets started=1 if one is back.
restore_foreign() {
	recent=0
	! restore_recent || recent=1
	listed=1
	query_list || listed=0
	if [ "$listed" -eq 0 ] && [ "$recent" -eq 0 ]; then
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
		if [ "$listed" -eq 1 ] && [ -n "$(pids_in "$p")" ]; then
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
		clear_marker
		started=1
	elif [ "$recent" -eq 1 ]; then
		if [ "$dry" -eq 1 ]; then
			printf '%s\n' "dry-run: restore started less than 60 s ago, $restore would not be run; wait up to 10 s for the shell"
			exit 0
		fi
		# The record stays, even if another shell was restarted.
		if ! wait_foreign; then
			printf '%s\n' "stable: restore already in progress, try again in a minute" >&2
			exit 1
		fi
	elif restore_usable; then
		if [ "$dry" -eq 1 ]; then
			spawn sh "$restore"
			started=1
			return 0
		fi
		if ! write_marker; then
			printf '%s\n' "stable: cannot write $marker; restore file not run, record kept" >&2
			exit 1
		fi
		if spawn sh "$restore"; then
			wait_foreign || true
		else
			clear_marker
		fi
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
	if ! query_list; then
		echo "stable: the running shells could not be listed" >&2
		exit 1
	fi
	pids=$(pids_in "$stable_root/quickshell/shell.qml")
	if [ -z "$pids" ]; then
		echo "stable: stable shell is not running" >&2
		exit 1
	fi
	for pid in $pids; do
		if ! stop_pid "$pid"; then
			printf '%s\n' "stable: stable shell is still running (pid $pid)" >&2
			exit 1
		fi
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
[ -z "$foreign" ] || ! foreign_listed || clear_marker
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
	[ "$r" != "$same_root" ] || [ "$path" != "$r/quickshell/shell.qml" ] ||
		[ ! -f "$r/scripts/run-shell.sh" ] || continue
	if [ "$r" != "$same_root" ] && [ -n "$(pids_in "$path")" ]; then
		# It never stopped (seen when dev was stopped): without the flag its
		# supervisor, if any, keeps it running. Nothing to start.
		flag_file="$runtime/stop-$(roothash "$r")"
		run rm -f "$flag_file" 2>/dev/null ||
			printf '%s\n' "stable: cannot remove stop flag $flag_file; $path will not be restarted if it exits" >&2
		printf '%s\n' "already running: $path"
		started=1
	elif [ "$path" = "$r/quickshell/shell.qml" ] && [ -f "$r/scripts/run-shell.sh" ]; then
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
