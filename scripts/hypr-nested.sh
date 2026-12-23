#!/bin/sh
# Start a nested Hyprland in a window, with a throwaway config dir.
# Usage: hypr-nested.sh [--root PATH] [--dev] [--config FILE] [--dry-run]
set -eu
unset CDPATH

die() {
	echo "hypr-nested: $*" >&2
	exit 1
}
usage() {
	die "usage: hypr-nested.sh [--root PATH] [--dev] [--config FILE] [--dry-run]"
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
dev=0
dry=0
config=""
have_config=0
while [ $# -gt 0 ]; do
	case "$1" in
	--root)
		[ $# -ge 2 ] || die "--root needs a path"
		root=$2
		shift 2
		;;
	--config)
		[ $# -ge 2 ] || die "--config needs a file"
		config=$2
		have_config=1
		shift 2
		;;
	--dev)
		dev=1
		shift
		;;
	--dry-run)
		dry=1
		shift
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
if [ "$have_config" -eq 1 ]; then
	[ -f "$config" ] || die "config file not found: $config"
fi
bin=${HYPRQS_HYPRLAND_BIN:-Hyprland}
lua_root=$(lua_escape "$root")
# The start handler is registered before the config, so an error there
# cannot skip it.
stub_text=$(
	printf 'HYPRQS_ROOT = "%s"\n' "$lua_root"
	cat <<'EOF'
hl.on("hyprland.start", function()
	pcall(function()
		local display = os.getenv("WAYLAND_DISPLAY") or "unknown"
		local sig = os.getenv("HYPRLAND_INSTANCE_SIGNATURE") or "unknown"
		local runtime = os.getenv("XDG_RUNTIME_DIR") or "unknown"
		io.stdout:write(
			"hypr-nested: WAYLAND_DISPLAY: ", display, "\n",
			"hypr-nested: instance signature: ", sig, "\n",
			"hypr-nested: control: hyprctl -i ", sig, "\n",
			"hypr-nested: stop: hyprctl -i ", sig, " dispatch 'hl.dsp.exit()'\n",
			"hypr-nested: log: ", runtime, "/hypr/", sig, "/hyprland.log\n")
		io.stdout:flush()
	end)
end)
EOF
	printf 'dofile(HYPRQS_ROOT .. "/hypr/hyprland.lua")\n'
)

if [ "$dry" -eq 1 ]; then
	env_text="HYPRQS_NESTED=1"
	[ "$dev" -eq 0 ] || env_text="$env_text HYPRQS_DEV=1"
	printf 'dry run: nothing is created or started\n'
	printf 'unset: HYPRLAND_INSTANCE_SIGNATURE\n'
	printf 'env: XDG_CONFIG_HOME=<tmp-xdg> %s\n' "$env_text"
	printf 'command: %s -c <tmp-stub>/hyprland.lua\n' "$bin"
	[ "$have_config" -eq 0 ] ||
		printf 'copy: %s -> <tmp-xdg>/hyprqs/config.json\n' "$config"
	printf 'stub <tmp-stub>/hyprland.lua:\n%s\n' "$stub_text"
	exit 0
fi

# Without a parent Wayland display Hyprland would take over the seat.
[ -n "${WAYLAND_DISPLAY:-}" ] || die "WAYLAND_DISPLAY is not set, run this inside a Wayland session"
[ -n "${XDG_RUNTIME_DIR:-}" ] || die "XDG_RUNTIME_DIR is not set"

stub_dir=""
xdg_dir=""
pid=""
caught=0
signals=0
reaped=0
armed=0
cleanup() {
	trap '' HUP INT TERM
	# timeout leads the child's process group and itself sends KILL 5 s
	# after a TERM that the child ignores.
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
printf '%s\n' "$stub_text" >"$stub"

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
	unset HYPRLAND_INSTANCE_SIGNATURE
	XDG_CONFIG_HOME=$xdg_dir
	HYPRQS_NESTED=1
	export XDG_CONFIG_HOME HYPRQS_NESTED
	if [ "$dev" -eq 1 ]; then
		HYPRQS_DEV=1
		export HYPRQS_DEV
	fi
	exec 7<&-
	exec timeout -k 5 0 sh -c 'echo >&9; exec 9>&-; exec "$@"' sh \
		"$bin" -c "$stub"
) &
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

status=0
if wait "$pid"; then
	reaped=1
else
	status=$? reaped=1
fi
kill -s TERM -- "-$pid" 2>/dev/null || :
pid=""
exit "$status"
