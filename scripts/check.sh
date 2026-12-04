#!/bin/sh
# Lint QML files and check shell logs.
#   check.sh qml <files...>   qmllint with the Quickshell build dir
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
usage: check.sh qml <files...>
       check.sh log <pid>
       check.sh all
EOF
	exit 2
}

repo_root() {
	CDPATH= cd -- "$(dirname -- "$0")/.." && pwd
}

setup_help() {
	cat >&2 <<EOF
check.sh: $1
Set up the qmllint build dir once (Lead, from the repo root):
  1. Create a placeholder quickshell/shell.qml:
       import Quickshell
       ShellRoot {}
  2. Create an empty quickshell/.qmlls.ini (gitignored).
  3. Run 'qs -p quickshell/shell.qml' for a few seconds so Quickshell
     fills .qmlls.ini, then stop that instance only
     ('qs kill -p quickshell/shell.qml').
Override the ini path with HYPRQS_QMLLS_INI.
EOF
	exit 2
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
		awk -v root="$_root/" '
			index($0, root) { print; next }
			/@[^[:space:]]*\.qml\[/ { print; next }
			/(^|[[:space:]])(WARN|ERROR)[[:space:]]+qml:/ { print }
		' |
		grep -E -v -e "$LOG_ALLOW" || true)
	[ -z "$_found" ] && return 0
	printf '%s\n' "$_found"
	return 1
}

cmd_qml() {
	[ "$#" -gt 0 ] || usage
	_root=$(repo_root)
	_ini=${HYPRQS_QMLLS_INI:-$_root/quickshell/.qmlls.ini}
	# .qmlls.ini is a symlink into $XDG_RUNTIME_DIR, so it dangles after reboot.
	if [ -L "$_ini" ] && [ ! -e "$_ini" ]; then
		setup_help "$_ini points to a missing target (cleared at reboot); redo step 3"
	fi
	[ -r "$_ini" ] || setup_help "missing $_ini"
	_build=$(sed -n 's/^buildDir="\(.*\)"/\1/p' "$_ini")
	[ -n "$_build" ] || setup_help "no buildDir in $_ini"
	if ! _lint=$(find_qmllint); then
		cat >&2 <<'EOF'
check.sh: no Qt 6 qmllint found (tried qmllint6, qmllint-qt6,
  /usr/lib/qt6/bin/qmllint, /usr/lib64/qt6/bin/qmllint, qmllint).
Install the Qt 6 declarative tools, or set QMLLINT=<path to qmllint>.
EOF
		exit 2
	fi
	_rc=0
	_out=$("$_lint" -I "$_build" -I /usr/lib/qt6/qml "$@" 2>&1) || _rc=$?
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
	_root=$(repo_root)
	if [ -z "$(find "$_root/quickshell" -name '*.qml' 2>/dev/null | head -n 1)" ]; then
		printf 'check.sh: no .qml files under %s/quickshell\n' "$_root" >&2
		exit 1
	fi
	find "$_root/quickshell" -name '*.qml' -exec sh "$_root/scripts/check.sh" qml {} +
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
