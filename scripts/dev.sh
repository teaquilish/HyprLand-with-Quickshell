#!/bin/sh
# Suspend every other Quickshell instance and run the dev shell of this repo.
# Usage: dev.sh [--dry-run]
# Back to normal: stable.sh
set -eu

script_dir=$(cd -P "$(dirname -- "$0")" && pwd -P)
dry=0

while [ $# -gt 0 ]; do
	case "$1" in
	--dry-run)
		dry=1
		shift
		;;
	*)
		echo "usage: dev.sh [--dry-run]" >&2
		exit 1
		;;
	esac
done

root=$(cd -P "$script_dir/.." && pwd -P)
dev_path="$root/quickshell/shell.qml"

if [ -z "${XDG_RUNTIME_DIR:-}" ]; then
	echo "dev: XDG_RUNTIME_DIR is not set" >&2
	exit 1
fi
runtime="$XDG_RUNTIME_DIR/hyprqs/${HYPRLAND_INSTANCE_SIGNATURE:-default}"
record="$runtime/suspended.json"
qs=${QS_BIN:-qs}
tab=$(printf '\t')

roothash() {
	printf '%s' "$1" | sha256sum | cut -c1-12
}

# Print "pid<TAB>config_path" per running instance, from qs list metadata only.
list_instances() {
	# -a: without it qs only lists instances of the default config.
	list=$("$qs" list -a -j 2>/dev/null) || list=""
	if command -v jq >/dev/null 2>&1; then
		# "!" marks a path with control chars (tab, newline, ...): skipped with a warning.
		printf '%s' "$list" | jq -r '.[]? | select(.config_path != null and .pid != null)
			| if (.config_path | explode | any(. < 32 or . == 127)) then "!\t\(.pid)"
			  else "\(.pid)\t\(.config_path)" end' 2>/dev/null || true
	else
		# Fallback: join all lines, one object per line, then pull config_path and pid.
		# Assumes flat objects; a path containing { is split apart and skipped (fail safe).
		printf '%s' "$list" | tr '\n\r' '  ' | tr '{' '\n' | awk '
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
				pid = $0
				if (!sub(/.*"pid"[[:space:]]*:[[:space:]]*/, "", pid)) next
				sub(/[^0-9].*/, "", pid)
				if (pid == "") next
				# "!" marks an entry the caller skips with a warning.
				if (bad) printf "!\t%s\n", pid
				else printf "%s\t%s\n", pid, s
			}'
	fi
}

# Hyprqs root of a config path, or nothing for any other shell.
hyprqs_root() {
	case "$1" in
	*/quickshell/shell.qml) ;;
	*) return 0 ;;
	esac
	r=${1%/quickshell/shell.qml}
	[ -f "$r/scripts/run-shell.sh" ] || return 0
	cd -P "$r" 2>/dev/null && pwd -P
}

json_str() {
	printf '"%s"' "$(printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g')"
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
	if command -v setsid >/dev/null 2>&1; then
		setsid -f "$@" </dev/null >/dev/null 2>&1
	else
		(nohup "$@" </dev/null >/dev/null 2>&1 &)
	fi
}

instances=$(list_instances)

# Instances to suspend: everything that is not the dev shell.
others=""
nl='
'
while IFS="$tab" read -r pid path; do
	[ -n "$pid" ] || continue
	if [ "$pid" = "!" ]; then
		echo "dev: skipping instance pid $path: path has control characters or unsupported escapes; left running" >&2
		continue
	fi
	[ "$path" = "$dev_path" ] && continue
	others="$others$pid$tab$path$nl"
done <<EOF
$instances
EOF

if [ "$dry" -eq 0 ]; then
	mkdir -p "$runtime"
fi

if [ -e "$record" ]; then
	# A second dev.sh keeps the original record; only recorded instances
	# (same pid and same path) are suspended.
	echo "dev: keeping existing $record"
	if command -v jq >/dev/null 2>&1; then
		recorded=$(jq -r '.instances[]? | "\(.pid)\t\(.path)"' "$record" 2>/dev/null) || recorded=""
	else
		# dev.sh writes one instance object per line; \\ goes through a placeholder.
		ph=$(printf '\001')
		recorded=$(sed -n "s/^{\"path\":\"\(.*\)\",\"pid\":\([0-9]*\),\"root\":.*\$/\2$tab\1/p" "$record" |
			sed 's/\\\\/'"$ph"'/g; s/\\"/"/g; s/'"$ph"'/\\/g')
	fi
	kept=""
	while IFS="$tab" read -r pid path; do
		[ -n "$pid" ] || continue
		if printf '%s\n' "$recorded" | grep -Fxq -- "$pid$tab$path"; then
			kept="$kept$pid$tab$path$nl"
		fi
	done <<EOF
$others
EOF
	others=$kept
else
	body=""
	sep=""
	while IFS="$tab" read -r pid path; do
		[ -n "$pid" ] || continue
		r=$(hyprqs_root "$path")
		if [ -n "$r" ]; then
			rj=$(json_str "$r")
		else
			rj=null
		fi
		body="$body$sep
{\"path\":$(json_str "$path"),\"pid\":$pid,\"root\":$rj}"
		sep=","
	done <<EOF
$others
EOF
	json="{\"instances\":[$body
]}"
	if [ "$dry" -eq 1 ]; then
		echo "dry-run: write $record:"
		printf '%s\n' "$json"
	else
		tmp=$(mktemp "$runtime/suspended.json.XXXXXX")
		printf '%s\n' "$json" >"$tmp"
		mv -f "$tmp" "$record"
		echo "dev: recorded suspended instances in $record"
	fi
fi

# Stop flags first, so supervising run-shell loops exit instead of restarting.
while IFS="$tab" read -r pid path; do
	[ -n "$pid" ] || continue
	r=$(hyprqs_root "$path")
	[ -n "$r" ] || continue
	[ "$r" = "$root" ] && continue
	run touch "$runtime/stop-$(roothash "$r")"
done <<EOF
$others
EOF

while IFS="$tab" read -r pid path; do
	[ -n "$pid" ] || continue
	echo "dev: suspending $path (pid $pid)"
	run "$qs" kill --pid "$pid" || echo "dev: could not stop pid $pid" >&2
done <<EOF
$others
EOF

run rm -f "$runtime/stop-$(roothash "$root")"

if [ "$dry" -eq 1 ]; then
	echo "dry-run: start $script_dir/run-shell.sh --dev --root $root (daemonized)"
else
	spawn "$script_dir/run-shell.sh" --dev --root "$root"
	echo "dev: started $root"
fi

# One look, no polling: the pid is known only if the dev shell already runs.
dev_pid=$(list_instances | awk -F "$tab" -v p="$dev_path" '$2 == p { print $1; exit }')
if [ -n "$dev_pid" ]; then
	echo "log: $qs log --pid $dev_pid"
else
	echo "log: $qs log --pid <pid>   (pid from: $qs list -a)"
fi
