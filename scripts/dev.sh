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
# The dev shell must be startable before anything is changed.
launcher="$script_dir/run-shell.sh"
if [ ! -f "$launcher" ] || [ ! -x "$launcher" ] || ! sh -n "$launcher"; then
	printf '%s\n' "dev: $launcher is not executable or has a syntax error; nothing changed" >&2
	exit 1
fi

runtime="$XDG_RUNTIME_DIR/hyprqs/${HYPRLAND_INSTANCE_SIGNATURE:-default}"
record="$runtime/suspended.json"
qs=${QS_BIN:-qs}
tab=$(printf '\t')
# Written by the user: how to start their own (not hyprqs) shell again.
restore="${XDG_CONFIG_HOME:-$HOME/.config}/hyprqs/restore-shell"

restore_usable() {
	# Errors of sh -n can quote the file, so they are dropped.
	[ -f "$restore" ] && [ -r "$restore" ] && [ -s "$restore" ] && sh -n "$restore" >/dev/null 2>&1
}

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
				pid = $0
				if (!sub(/.*"pid"[[:space:]]*:[[:space:]]*/, "", pid)) pid = ""
				sub(/[^0-9].*/, "", pid)
				# A cut entry may have its pid behind the cut; still warn.
				if (pid == "" && !closed) pid = "?"
				if (pid == "") next
				# "!" marks an entry the caller skips with a warning.
				if (bad) printf "!\t%s\n", pid
				else printf "%s\t%s\n", pid, s
			}'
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

# True only if a fresh qs list, readable in every row, does not have pid $1.
pid_gone() {
	list=$("$qs" list -a -j </dev/null 2>/dev/null) || return 1
	t=${list#"${list%%[![:space:]]*}"}
	t=${t%"${t##*[![:space:]]}"}
	[ "$t" != "No running instances." ] || return 0
	rc=0
	if command -v jq >/dev/null 2>&1; then
		printf '%s' "$t" | jq -e -s 'length == 1 and (.[0] | type == "array" and all(.[]; type == "object"
			and (.config_path | type == "string" and . != "")
			and (.pid | type == "number" and . > 0 and . == floor)))' >/dev/null 2>&1 || return 1
		printf '%s' "$t" | jq -e --argjson p "$1" 'any(.[]; .pid == $p)' >/dev/null 2>&1 || rc=$?
	else
		rows=$(parse_rows "$t") || return 1
		printf '%s\n' "$rows" | grep -q "^$1$tab" || rc=$?
	fi
	# Only exit code 1 means absent; anything above it is an error.
	[ "$rc" -eq 1 ]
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

# Quote a path for a copyable command line, only where needed.
shq() {
	case "$1" in
	*[!A-Za-z0-9_./-]*) printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")" ;;
	*) printf '%s' "$1" ;;
	esac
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
# "pid<TAB>path<TAB>root" per recorded instance; stop flags use these roots.
recorded_roots=""
while IFS="$tab" read -r pid path; do
	[ -n "$pid" ] || continue
	if [ "$pid" = "!" ]; then
		printf '%s\n' "dev: skipping instance pid $path: path has control characters or unsupported escapes; left running" >&2
		continue
	fi
	[ "$path" = "$dev_path" ] && continue
	others="$others$pid$tab$path$nl"
done <<EOF
$instances
EOF

have_record=0
if [ -e "$record" ]; then
	have_record=1
	# A second dev.sh keeps the original record; only recorded instances
	# (same pid and same path) are suspended.
	printf '%s\n' "dev: keeping existing $record"
	if command -v jq >/dev/null 2>&1; then
		recorded=$(jq -r '.instances[]? | objects
			| select((.pid | type == "number") and (.path | type == "string")
				and (.path | explode | all(. >= 32 and . != 127)))
			| "\(.pid)\t\(.path)"' "$record" 2>/dev/null) || recorded=""
	else
		# dev.sh writes one instance object per line; \\ goes through a placeholder.
		ph=$(printf '\001')
		recorded=$(sed -n "s/^{\"path\":\"\(.*\)\",\"pid\":\([0-9]*\),\"root\":.*\$/\2$tab\1/p" "$record" |
			sed 's/\\\\/'"$ph"'/g; s/\\"/"/g; s/'"$ph"'/\\/g')
	fi
	# Foreign is what the record says (root null), not what the folder holds now.
	if command -v jq >/dev/null 2>&1; then
		recorded_foreign=$(jq -r '.instances[]? | objects
			| select((.pid | type == "number") and (.path | type == "string") and .root == null)
			| "\(.pid)\t\(.path)"' "$record" 2>/dev/null) || recorded_foreign=""
	else
		recorded_foreign=$(sed -n "s/^{\"path\":\"\(.*\)\",\"pid\":\([0-9]*\),\"root\":null}[],]*\$/\2$tab\1/p" "$record" |
			sed 's/\\\\/'"$ph"'/g; s/\\"/"/g; s/'"$ph"'/\\/g')
	fi
	if command -v jq >/dev/null 2>&1; then
		recorded_roots=$(jq -r '.instances[]? | objects
			| select((.pid | type == "number") and (.path | type == "string") and (.root | type == "string"))
			| "\(.pid)\t\(.path)\t\(.root)"' "$record" 2>/dev/null) || recorded_roots=""
	else
		recorded_roots=$(sed -n "s/^{\"path\":\"\(.*\)\",\"pid\":\([0-9]*\),\"root\":\"\(.*\)\"}[],]*\$/\2$tab\1$tab\3/p" "$record" |
			sed 's/\\\\/'"$ph"'/g; s/\\"/"/g; s/'"$ph"'/\\/g')
	fi
	kept=""
	while IFS="$tab" read -r pid path; do
		[ -n "$pid" ] || continue
		if printf '%s\n' "$recorded" | grep -Fxq -- "$pid$tab$path"; then
			kept="$kept$pid$tab$path$nl"
		else
			printf 'not suspended: %s (pid %s); stop with: qs kill --pid %s\n' "$path" "$pid" "$pid" >&2
		fi
	done <<EOF
$others
EOF
	others=$kept
fi

# Refuse before any change if a foreign shell could not be brought back.
if ! restore_usable; then
	refused=0
	while IFS="$tab" read -r pid path; do
		[ -n "$pid" ] || continue
		if [ "$have_record" -eq 1 ]; then
			printf '%s\n' "$recorded_foreign" | grep -Fxq -- "$pid$tab$path" || continue
		else
			[ -z "$(hyprqs_root "$path")" ] || continue
		fi
		printf 'dev: not a hyprqs shell: %s; restore file: %s; put the command that starts this shell in that file\n' "$path" "$restore" >&2
		refused=1
	done <<EOF
$others
EOF
	[ "$refused" -eq 0 ] || exit 1
fi

if [ "$dry" -eq 0 ]; then
	mkdir -p "$runtime"
fi

if [ "$have_record" -eq 0 ]; then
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
		recorded_roots="$recorded_roots$pid$tab$path$tab$r$nl"
		body="$body$sep
{\"path\":$(json_str "$path"),\"pid\":$pid,\"root\":$rj}"
		sep=","
	done <<EOF
$others
EOF
	json="{\"instances\":[$body
]}"
	if [ "$dry" -eq 1 ]; then
		printf '%s\n' "dry-run: write $record:"
		printf '%s\n' "$json"
	else
		tmp=$(mktemp "$runtime/suspended.json.XXXXXX")
		printf '%s\n' "$json" >"$tmp"
		mv -f "$tmp" "$record"
		printf '%s\n' "dev: recorded suspended instances in $record"
	fi
fi

# Recorded root of instance $1 (pid) $2 (path), empty for a shell that is not hyprqs.
root_of() {
	printf '%s\n' "$recorded_roots" | HYPRQS_KEY="$1$tab$2$tab" awk '
		BEGIN { k = ENVIRON["HYPRQS_KEY"] }
		index($0, k) == 1 { print substr($0, length(k) + 1); exit }'
}

# Stop flags first, so supervising run-shell loops exit instead of restarting.
while IFS="$tab" read -r pid path; do
	[ -n "$pid" ] || continue
	r=$(root_of "$pid" "$path")
	[ -n "$r" ] || continue
	[ "$r" = "$root" ] && continue
	run touch "$runtime/stop-$(roothash "$r")"
done <<EOF
$others
EOF

# Instances not yet stopped, the current one first.
left=$others
while IFS="$tab" read -r pid path; do
	[ -n "$pid" ] || continue
	printf '%s\n' "dev: suspending $path (pid $pid)"
	if ! run "$qs" kill --pid "$pid" </dev/null; then
		printf '%s\n' "dev: could not stop pid $pid" >&2
		if ! pid_gone "$pid"; then
			# These keep running, so their supervisors must keep restarting them.
			while IFS="$tab" read -r p q; do
				[ -n "$p" ] || continue
				r=$(root_of "$p" "$q")
				[ -n "$r" ] || continue
				flag_file="$runtime/stop-$(roothash "$r")"
				rm -f "$flag_file" 2>/dev/null || printf '%s\n' "dev: cannot remove stop flag $flag_file" >&2
			done <<EOT
$left
EOT
			printf '%s\n' "dev: still running or cannot be checked: $path (pid $pid); dev shell not started, record kept; scripts/stable.sh restores the others" >&2
			exit 1
		fi
	fi
	left=${left#*"$nl"}
done <<EOF
$others
EOF

run rm -f "$runtime/stop-$(roothash "$root")"

if [ "$dry" -eq 1 ]; then
	printf '%s\n' "dry-run: start sh $launcher --dev --root $root (daemonized)"
elif spawn sh "$launcher" --dev --root "$root"; then
	printf '%s\n' "dev: started $root"
else
	printf '%s\n' "dev: no dev shell was started; scripts/stable.sh brings the old shell back" >&2
	exit 1
fi

printf 'log: qs log -p %s\n' "$(shq "$dev_path")"
