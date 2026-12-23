#!/bin/sh
# Validate the Hyprland Lua config without starting a compositor.
# Usage: hypr-check.sh [--root PATH] [--only mod[,mod...]] [--config FILE]
# Code at file level of the config (hl.exec_cmd, os.execute) still runs.
set -eu
unset CDPATH

die() {
	echo "hypr-check: $*" >&2
	exit 1
}
usage() {
	die "usage: hypr-check.sh [--root PATH] [--only mod[,mod...]] [--config FILE]"
}
# Text escaped for use inside a double-quoted Lua string.
lua_escape() {
	printf '%s' "$1" |
		sed 's/\\/\\\\/g; s/"/\\"/g; s/\r/\\r/g' |
		awk 'NR > 1 { printf "\\n" } { printf "%s", $0 }'
}

nl='
'
# The "x" keeps $( ) from stripping newlines that belong to a path.
script_dir=$(dirname -- "$0" && printf x)
script_dir=$(cd -P -- "${script_dir%"$nl"x}" && pwd -P && printf x)
script_dir=${script_dir%"$nl"x}
root="$script_dir/.."
only=""
have_only=0
config=""
have_config=0
while [ $# -gt 0 ]; do
	case "$1" in
	--root)
		[ $# -ge 2 ] || die "--root needs a path"
		root=$2
		shift 2
		;;
	--only)
		[ $# -ge 2 ] || die "--only needs a module list"
		only=$2
		have_only=1
		shift 2
		;;
	--config)
		[ $# -ge 2 ] || die "--config needs a file"
		config=$2
		have_config=1
		shift 2
		;;
	*)
		usage
		;;
	esac
done

[ -n "$root" ] || die "root not found"
root=$(cd -P -- "$root" 2>/dev/null && pwd -P && printf x) || die "root not found"
root=${root%"$nl"x}
case "$root" in
*"$nl"*) die "root must not contain a newline" ;;
*';'* | *'?'*) die "root must not contain ';' or '?' (Lua package.path): $root" ;;
esac
if [ "$have_only" -eq 1 ]; then
	case "$only" in
	'' | ,* | *, | *,,*) die "--only: empty module name" ;;
	*[!A-Za-z0-9_.,-]*) die "--only: invalid module name in: $only" ;;
	esac
fi
if [ "$have_config" -eq 1 ]; then
	[ -f "$config" ] || die "config file not found: $config"
fi

stub_dir=""
xdg_dir=""
pid=""
cat_pid=""
caught=0
signals=0
reaped=0
armed=0
cleanup() {
	trap '' HUP INT TERM
	# timeout leads the child's process group and itself sends KILL 5 s
	# after a TERM that the child ignores.
	# cat is in our own group: signal its pid only. KILL, because a TERM
	# can be lost in a shell that has only just forked.
	if [ -n "$cat_pid" ]; then
		kill -s KILL "$cat_pid" 2>/dev/null || :
		wait "$cat_pid" 2>/dev/null || :
		cat_pid=""
	fi
	if [ -n "$pid" ]; then
		# Once reaped, the number may belong to another process.
		if [ "$reaped" -eq 0 ]; then
			kill -s TERM "$pid" 2>/dev/null || :
			wait "$pid" 2>/dev/null || :
		fi
		kill -s KILL -- "-$pid" 2>/dev/null || :
		pid=""
	fi
	[ -z "$stub_dir" ] || rm -rf -- "$stub_dir" || :
	[ -z "$xdg_dir" ] || rm -rf -- "$xdg_dir" || :
}
# Clean up here, not only on EXIT: the signal may have interrupted cleanup setup.
finish() {
	cleanup
	exit "$caught"
}
# While disarmed (mktemp, fork) a signal is only recorded; arm acts on it.
on_signal() {
	caught=$1
	signals=$((signals + 1))
	[ "$armed" -eq 0 ] || finish
}
arm() {
	armed=1
	[ "$caught" -eq 0 ] || finish
}
# Call only inside $( ): that subshell ignores signals, so a directory
# is never made but left unrecorded.
new_dir() {
	trap '' HUP INT TERM
	mktemp -d "${TMPDIR:-/tmp}/$1.XXXXXX"
}
# Known limit: very rarely, a TERM arriving in the first milliseconds after
# launch is not handled. The script, its child and its temp dirs then stay
# until the child ends or a second TERM is sent.
trap cleanup EXIT
trap 'on_signal 129' HUP
trap 'on_signal 130' INT
trap 'on_signal 143' TERM
stub_dir=$(new_dir hyprqs-stub) || { arm; die "mktemp failed"; }
xdg_dir=$(new_dir hyprqs-xdg) || { arm; die "mktemp failed"; }
arm
if [ "$have_config" -eq 1 ]; then
	mkdir -p -- "$xdg_dir/hyprqs"
	cp -- "$config" "$xdg_dir/hyprqs/config.json"
fi

stub="$stub_dir/hyprland.lua"
lua_root=$(lua_escape "$root")
{
	printf 'HYPRQS_ROOT = "%s"\n' "$lua_root"
	if [ "$have_only" -eq 1 ]; then
		printf 'package.path = HYPRQS_ROOT .. "/hypr/?.lua;" .. HYPRQS_ROOT .. "/hypr/modules/?.lua"\n'
		printf 'package.cpath = ""\n'
		printf 'require("lib.config")\n'
		# Names are validated above: no spaces or glob characters.
		# shellcheck disable=SC2046
		printf 'require("%s")\n' $(printf '%s' "$only" | tr ',' ' ')
	else
		printf 'dofile(HYPRQS_ROOT .. "/hypr/hyprland.lua")\n'
	fi
} >"$stub"

out="$stub_dir/output"
# Modules must come from the root only.
unset LUA_PATH LUA_CPATH LUA_PATH_5_5 LUA_CPATH_5_5
# In the background: a trap runs during wait, not during a foreground command.
status=0
# A TERM sent before timeout has set its handlers can be lost. The command it
# starts reports back on fd 9; end of file means it never got that far.
ready="$stub_dir/ready"
mkfifo -- "$ready"
# Read and write ends, opened so that no open can block.
exec 8<>"$ready"
exec 9>"$ready" 7<"$ready"
exec 8>&-
armed=0
(
	XDG_CONFIG_HOME=$xdg_dir
	export XDG_CONFIG_HOME
	exec 7<&-
	exec timeout -k 5 0 sh -c 'echo >&9; exec 9>&-; exec "$@"' sh \
		"${HYPRQS_HYPRLAND_BIN:-Hyprland}" --verify-config -c "$stub"
) >"$out" 2>&1 &
pid=$!
exec 9>&-
# A signal can fail the read: retry then. Any other failure is end of file.
while :; do
	seen=$signals
	read -r _ <&7 && break
	[ "$signals" -ne "$seen" ] || break
done
exec 7<&-
arm
if wait "$pid"; then
	reaped=1
else
	status=$? reaped=1
fi
kill -s TERM -- "-$pid" 2>/dev/null || :
pid=""
# In the background, so that a stalled stdout does not delay the traps.
cat_status=0
armed=0
cat -- "$out" &
cat_pid=$!
arm
if wait "$cat_pid"; then
	cat_pid=""
else
	cat_status=$? cat_pid=""
fi
[ "$status" -eq 0 ] || exit "$status"
# Errors can exit 0 in principle: only "config ok" may follow the result line.
awk '
	{ sub(/[ \t\r]+$/, "") }
	$0 == "======== Config parsing result:" { seen = 1; next }
	seen && $0 != "" && $0 != "config ok" { bad = 1 }
	END { exit bad }
' "$out" || exit 1
[ "$cat_status" -eq 0 ] || exit 1
