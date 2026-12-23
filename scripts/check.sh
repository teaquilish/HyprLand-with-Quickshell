#!/bin/sh
# Lint QML files and check shell logs.
#   check.sh qml <files...>   qmllint on a temp copy with generated qmldir files
#   check.sh log <pid>        WARN/ERROR lines from hyprqs files in the log
#   check.sh all              qml on every quickshell/**/*.qml
set -eu

# qmllint findings that are known false positives (one ERE per line).
QML_ALLOW='Type PanelWindow is not creatable\..*\[uncreatable-type\]'

# Log lines allowed while another shell owns these bus names (one ERE per line).
LOG_ALLOW='NotificationServer.*already registered
StatusNotifierWatcher.*already registered'

usage() {
	cat >&2 <<'EOF'
usage: check.sh qml <files...>   lint QML files (shell files via a temp copy)
       check.sh log <pid>         WARN/ERROR lines from hyprqs files in the log
       check.sh all               lint every .qml under the shell dir
Shell dir: HYPRQS_SHELL_ROOT (default <repo>/quickshell).
EOF
	exit 2
}

repo_root() {
	CDPATH= cd -- "$(dirname -- "$0")/.." && pwd
}

# The Qt 6 qmllint. A bare 'qmllint' on PATH may be the Qt 5 one
# (prints "qmllint 1.0"), so it is used only when it reports Qt 6 or later.
find_qmllint() {
	if [ -n "${QMLLINT:-}" ]; then
		printf '%s\n' "$QMLLINT"
		return 0
	fi
	for _c in qmllint6 qmllint-qt6; do
		if command -v "$_c" >/dev/null 2>&1; then
			printf '%s\n' "$_c"
			return 0
		fi
	done
	for _c in /usr/lib/qt6/bin/qmllint /usr/lib64/qt6/bin/qmllint; do
		if [ -x "$_c" ]; then
			printf '%s\n' "$_c"
			return 0
		fi
	done
	if command -v qmllint >/dev/null 2>&1 &&
		qmllint --version 2>/dev/null | grep -q -E 'qmllint ([6-9]|[1-9][0-9])\.'; then
		printf '%s\n' qmllint
		return 0
	fi
	return 1
}

# stdin: qmllint output. Prints findings not in QML_ALLOW; exit 1 if any.
qml_filter() {
	_found=$(grep -E '^(Warning|Error|Critical|Fatal)[^:]*:' | grep -E -v -e "$QML_ALLOW" || true)
	[ -z "$_found" ] && return 0
	printf '%s\n' "$_found"
	return 1
}

# stdin: Quickshell log. $1: shell root. Prints offending lines; exit 1 if any.
log_filter() {
	_root=$1
	# hyprqs line: WARN/ERROR that (a) names a shell file as "@<rel>.qml[",
	# (b) names a path under the shell root (plain or file:// URL), or
	# (c) has category "qml:" (console.warn/error from our code; the log
	# belongs to our shell's pid). qs log colours output; strip ANSI first.
	_esc=$(printf '\033')
	_found=$(sed "s/${_esc}\[[0-9;]*m//g" |
		grep -E '(^|[[:space:]])(WARN|ERROR)([[:space:]:]|$)' |
		HYPRQS_LOG_ROOT="$_root/" awk '
			BEGIN { root = ENVIRON["HYPRQS_LOG_ROOT"] }
			index($0, root) { print; next }
			/@[^[:space:]]*\.qml\[/ { print; next }
			/(^|[[:space:]])(WARN|ERROR)[[:space:]]+qml:/ { print }
		' |
		grep -E -v -e "$LOG_ALLOW" || true)
	[ -z "$_found" ] && return 0
	printf '%s\n' "$_found"
	return 1
}

# Absolute shell dir (HYPRQS_SHELL_ROOT or <repo>/quickshell); exit 2 if missing.
shell_dir() {
	_sd=${HYPRQS_SHELL_ROOT:-$(repo_root)/quickshell}
	if [ ! -d "$_sd" ]; then
		printf 'check.sh: shell dir not found: %s\n' "$_sd" >&2
		exit 2
	fi
	CDPATH= cd -- "$_sd" && pwd -P
}

# $1: file. Prints its absolute path (dir part through pwd -P); exit 2 if missing.
abs_file() {
	if [ ! -f "$1" ]; then
		printf 'check.sh: no such file: %s\n' "$1" >&2
		exit 2
	fi
	_d=$(CDPATH= cd -- "$(dirname -- "$1")" && pwd -P)
	printf '%s/%s\n' "$_d" "$(basename -- "$1")"
}

# $1: file. Prints "internal ", "singleton " or both (Quickshell 0.3.2 rule):
# only lines before the first line containing "{" count.
qml_pragmas() {
	awk '
		index($0, "{") { exit }
		{ t = $0; gsub(/^[ \t\r]+|[ \t\r]+$/, "", t) }
		t == "//@ pragma Internal" { internal = 1 }
		t == "pragma Singleton" { singleton = 1 }
		END {
			if (internal) printf "internal "
			if (singleton) printf "singleton "
		}
	' "$1"
}

# $1: copied folder, $2: its path below qs ("" for qs itself), $3: source folder.
write_qmldir() {
	if [ -f "$3/qmldir" ]; then
		cp -- "$3/qmldir" "$1/qmldir"
		return 0
	fi
	{
		if [ -z "$2" ]; then
			printf 'module qs\n'
		else
			case $2 in
			*[!A-Za-z0-9_/]*) ;;
			*) printf 'module qs.%s\n' "$(printf '%s' "$2" | tr '/' '.')" ;;
			esac
		fi
		for _f in "$1"/*.qml; do
			[ -f "$_f" ] || continue
			_b=$(basename -- "$_f")
			case $_b in
			[ABCDEFGHIJKLMNOPQRSTUVWXYZ]*) printf '%s\n' "$_b" ;;
			esac
		done | LC_ALL=C sort | while IFS= read -r _b; do
			_n=${_b%.qml}
			printf '%s%s 1.0 %s\n' "$(qml_pragmas "$1/$_b")" "$_n" "$_b"
		done
	} >"$1/qmldir"
}

# $1: shell dir, $2: temp dir. Copies *.qml and *.js to $2/qs and writes qmldir files.
make_lint_copy() {
	mkdir -p -- "$2/qs"
	find "$1" -type f \( -name '*.qml' -o -name '*.js' \) | while IFS= read -r _f; do
		_rel=${_f#"$1"/}
		mkdir -p -- "$2/qs/$(dirname -- "$_rel")"
		cp -- "$_f" "$2/qs/$_rel"
	done
	find "$2/qs" -type d | while IFS= read -r _d; do
		if [ "$_d" = "$2/qs" ]; then
			write_qmldir "$_d" "" "$1"
		else
			_rel=${_d#"$2/qs/"}
			write_qmldir "$_d" "$_rel" "$1/$_rel"
		fi
	done
}

# $1: resolved shell dir. Symlinked QML, JS or folders would be left out of the
# lint copy, so they are rejected (exit 2). Links are not followed; runs once.
_scanned=0
check_links() {
	[ "$_scanned" -eq 0 ] || return 0
	_links=$(find "$1" -type l -exec sh -c '
		for p do
			case $p in
			*.qml | *.js) ;;
			*) [ -d "$p" ] || continue ;;
			esac
			printf "%s: symlinked QML/JS not supported (shell ID changes, NOTES 4.3)\n" "$p"
		done' sh {} +) || exit 2
	if [ -n "$_links" ]; then
		printf '%s\n' "$_links" >&2
		exit 2
	fi
	_scanned=1
}

_tmp=
cleanup() {
	if [ -n "$_tmp" ]; then
		rm -rf -- "$_tmp"
	fi
	_tmp=
}

cmd_qml() {
	[ "$#" -gt 0 ] || usage
	_sd=$(shell_dir)
	check_links "$_sd"
	if ! _lint=$(find_qmllint); then
		cat >&2 <<'EOF'
check.sh: no Qt 6 qmllint found (tried qmllint6, qmllint-qt6,
  /usr/lib/qt6/bin/qmllint, /usr/lib64/qt6/bin/qmllint, qmllint).
Install the Qt 6 declarative tools, or set QMLLINT=<path to qmllint>.
EOF
		exit 2
	fi
	# Resolve every argument first: a missing file stops before any copy.
	_nargs=$#
	for _a in "$@"; do
		_abs=$(abs_file "$_a")
		set -- "$@" "$_abs"
	done
	shift "$_nargs"

	trap cleanup EXIT
	trap 'exit 130' INT
	trap 'exit 143' TERM
	_tmp=$(mktemp -d "${TMPDIR:-/tmp}/hyprqs-check.XXXXXX")
	# Physical path: qmllint prints resolved paths, so a symlinked TMPDIR
	# would defeat the copy-to-source path replace. Resolve into a second
	# variable so cleanup still has the temp dir if cd fails.
	_tmp_real=$(CDPATH= cd -- "$_tmp" && pwd -P)
	_tmp=$_tmp_real
	make_lint_copy "$_sd" "$_tmp"

	# Files inside the shell dir are linted through their copy.
	for _a in "$@"; do
		case $_a in
		"$_sd"/*)
			_c="$_tmp/qs/${_a#"$_sd"/}"
			[ -f "$_c" ] || _c=$_a
			;;
		*) _c=$_a ;;
		esac
		set -- "$@" "$_c"
	done
	shift "$_nargs"

	_rc=0
	_out=$("$_lint" -I "$_tmp" "$@" 2>&1) || _rc=$?
	# Name source files, not copies (literal replace, no regex from paths).
	_out=$(printf '%s\n' "$_out" | HYPRQS_FROM="$_tmp/qs/" HYPRQS_TO="$_sd/" awk '
		BEGIN { from = ENVIRON["HYPRQS_FROM"]; to = ENVIRON["HYPRQS_TO"] }
		{
			line = $0; res = ""
			while ((i = index(line, from)) > 0) {
				res = res substr(line, 1, i - 1) to
				line = substr(line, i + length(from))
			}
			print res line
		}
	')
	cleanup
	if ! printf '%s\n' "$_out" | qml_filter; then
		exit 1
	fi
	if [ "$_rc" -ne 0 ]; then
		printf '%s\n' "$_out"
		printf 'check.sh: qmllint exited %s\n' "$_rc" >&2
		exit 1
	fi
	printf 'qml: ok (%s files)\n' "$#"
}

cmd_log() {
	[ "$#" -eq 1 ] || usage
	case $1 in '' | *[!0-9]*) usage ;; esac
	_root=${HYPRQS_SHELL_ROOT:-$(repo_root)/quickshell}
	_rc=0
	_out=$("${QS_BIN:-qs}" log --pid "$1" 2>&1) || _rc=$?
	if [ "$_rc" -ne 0 ]; then
		printf '%s\n' "$_out" >&2
		printf 'check.sh: qs log exited %s\n' "$_rc" >&2
		exit 1
	fi
	if ! printf '%s\n' "$_out" | log_filter "$_root"; then
		exit 1
	fi
	printf 'log: ok\n'
}

cmd_all() {
	[ "$#" -eq 0 ] || usage
	_sd=$(shell_dir)
	check_links "$_sd"
	_list=$(find "$_sd" -type f -name '*.qml' | LC_ALL=C sort)
	if [ -z "$_list" ]; then
		printf 'check.sh: no .qml files under %s\n' "$_sd" >&2
		exit 1
	fi
	# One qmllint run over all files (names with newlines not supported).
	_ifs=$IFS
	IFS='
'
	set -f
	# shellcheck disable=SC2086
	set -- $_list
	set +f
	IFS=$_ifs
	cmd_qml "$@"
}

main() {
	[ "$#" -gt 0 ] || usage
	_cmd=$1
	shift
	case $_cmd in
	qml) cmd_qml "$@" ;;
	log) cmd_log "$@" ;;
	all) cmd_all "$@" ;;
	*) usage ;;
	esac
}

# Test seam: HYPRQS_CHECK_SOURCE=1 . scripts/check.sh loads the functions only.
[ "${HYPRQS_CHECK_SOURCE:-0}" = 1 ] || main "$@"
