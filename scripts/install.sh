#!/bin/sh
# Install the hyprqs Hyprland entry stub, user config and generated GPU rules.
# Usage: install.sh [--root PATH] [--regen-gpu] [--dry-run]
# Never installs packages and never reads an existing ~/.config/hypr: a
# previous config is moved unread to a backup dir recorded in the manifest.
# Test overrides: HYPRQS_DETECT_GPU (file with detect-gpu.sh output),
# HYPRQS_SYSFS (prefix for /sys and /dev reads, default empty).
set -eu

script_dir=$(cd -P "$(dirname -- "$0")" && pwd -P)
root="$script_dir/.."
regen=0
dry=0

usage() {
	echo "usage: install.sh [--root PATH] [--regen-gpu] [--dry-run]" >&2
	exit 1
}

while [ $# -gt 0 ]; do
	case "$1" in
	--root)
		[ $# -ge 2 ] || { echo "install: --root needs a path" >&2; exit 1; }
		root=$2
		shift 2
		;;
	--regen-gpu)
		regen=1
		shift
		;;
	--dry-run)
		dry=1
		shift
		;;
	*) usage ;;
	esac
done

nl='
'
# D0164 2a: reject inputs the manifest JSON and the Lua stub cannot
# round-trip, before any write and in dry-run too. Say which input was
# rejected; never echo the offending characters.
# Raw argument first: command substitution during resolution strips a
# trailing newline, so a path ending in LF would slip past the resolved
# check below (review follow-up, major 1).
case $root in
*[[:cntrl:]]* | *'"'* | *'\'*)
	echo "install: refusing: the root path argument contains a control character, quote or backslash" >&2
	exit 1
	;;
esac

# Resolve the physical path. The sentinel keeps a trailing newline that
# belongs to the directory name itself, which $(pwd -P) would strip; then
# drop the sentinel and the single newline pwd adds.
if ! resolved=$(cd -P "$root" 2>/dev/null && { pwd -P; printf X; }); then
	echo "install: root not found" >&2
	exit 1
fi
root=${resolved%X}
root=${root%$nl}
case $root in
*[[:cntrl:]]* | *'"'* | *'\'*)
	echo "install: refusing: the resolved root path contains a control character, quote or backslash" >&2
	exit 1
	;;
esac

if [ -z "${HOME:-}" ]; then
	echo "install: HOME is not set" >&2
	exit 1
fi
cfg=${XDG_CONFIG_HOME:-$HOME/.config}
state=${XDG_STATE_HOME:-$HOME/.local/state}
# XDG_CACHE_HOME: install writes nothing to the cache.
# Control characters would break the manifest JSON: refuse before writing.
for d in "$cfg" "$state"; do
	case $d in
	*[[:cntrl:]]*)
		echo "install: refusing: the HOME or XDG_* derived directory contains a control character" >&2
		exit 1
		;;
	esac
done

hypr_dir="$cfg/hypr"
stub="$hypr_dir/hyprland.lua"
qs_dir="$cfg/hyprqs"
user_cfg="$qs_dir/config.json"
gen_dir="$qs_dir/generated"
gpu_file="$gen_dir/gpu.lua"
state_dir="$state/hyprqs"
manifest="$state_dir/install.json"

# Here HYPRQS_SYSFS is a fake filesystem root holding sys/ and dev/;
# detect-gpu.sh takes the sys dir itself, so it gets "$prefix/sys".
prefix=${HYPRQS_SYSFS:-}

say() { printf 'install: %s\n' "$*"; }
warn() { printf 'install: warning: %s\n' "$*" >&2; }

# Action helpers: in dry-run mode they only print.
do_mkdir() {
	if [ "$dry" = 1 ]; then
		say "[dry-run] would create dir $1"
	else
		mkdir -p "$1"
		say "created dir $1"
	fi
}

# Write $2 plus a final newline to $1 atomically; skip if content is equal.
# $3 = nocompare: never read $1 (files install does not own, rule B2).
# Returns 0 if written (or would be), 1 if unchanged.
write_file() {
	if [ "${3:-}" != nocompare ] && [ -f "$1" ] && [ ! -L "$1" ] &&
		[ "$(cat "$1")" = "$2" ]; then
		return 1
	fi
	if [ "$dry" = 1 ]; then
		say "[dry-run] would write $1"
	else
		tmp="$1.hyprqs-tmp.$$"
		printf '%s\n' "$2" >"$tmp"
		mv -f "$tmp" "$1"
		say "wrote $1"
	fi
	return 0
}

json_esc() {
	printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

# ---------------------------------------------------------------- deps

check_deps() {
	missing=""
	optional=""
	for pair in Hyprland:hyprland qs:quickshell wl-copy:wl-clipboard \
		cliphist:cliphist grim:grim slurp:slurp; do
		command -v "${pair%%:*}" >/dev/null 2>&1 || missing="$missing ${pair#*:}"
	done
	for pair in ddcutil:ddcutil brightnessctl:brightnessctl satty:satty \
		powerprofilesctl:power-profiles-daemon; do
		command -v "${pair%%:*}" >/dev/null 2>&1 || optional="$optional ${pair#*:}"
	done

	# Qt image format plugins (qt6-imageformats: WebP, qt6-svg: SVG).
	plugin_dirs=""
	for q in qtpaths6 qtpaths-qt6; do
		if command -v "$q" >/dev/null 2>&1; then
			d=$("$q" --query QT_INSTALL_PLUGINS 2>/dev/null || true)
			[ -n "$d" ] && plugin_dirs="$plugin_dirs$nl$d"
		fi
	done
	old_ifs=$IFS
	IFS=:
	for d in ${QT_PLUGIN_PATH:-}; do
		[ -n "$d" ] && plugin_dirs="$plugin_dirs$nl$d"
	done
	IFS=$old_ifs
	plugin_dirs="$plugin_dirs$nl/usr/lib/qt6/plugins$nl/usr/lib64/qt6/plugins"
	plugin_dirs="$plugin_dirs$nl/usr/lib/x86_64-linux-gnu/qt6/plugins$nl/usr/lib/aarch64-linux-gnu/qt6/plugins"
	for pair in libqwebp.so:qt6-imageformats libqsvg.so:qt6-svg; do
		found=0
		while IFS= read -r d; do
			[ -n "$d" ] || continue
			if [ -e "$d/imageformats/${pair%%:*}" ]; then
				found=1
				break
			fi
		done <<EOF
$plugin_dirs
EOF
		[ "$found" = 1 ] || missing="$missing ${pair#*:}"
	done

	# Fonts via fontconfig.
	if command -v fc-list >/dev/null 2>&1; then
		fams=$(fc-list : family 2>/dev/null || true)
		printf '%s\n' "$fams" | grep -Eiq '(^|,)Inter( Variable)?(,|$)' ||
			missing="$missing inter-font"
		printf '%s\n' "$fams" | grep -Eiq '(^|,)JetBrainsMono Nerd Font(,|$)' ||
			missing="$missing ttf-jetbrains-mono-nerd"
		printf '%s\n' "$fams" | grep -Eiq '(^|,)Material Symbols' ||
			optional="$optional ttf-material-symbols-variable"
	else
		missing="$missing fontconfig"
	fi

	if [ -n "$optional" ]; then
		say "optional packages not found (features hidden):$optional"
	fi
	if [ -n "$missing" ]; then
		say "missing required packages (Arch names):$missing"
		return 1
	fi
	say "dependencies ok"
	return 0
}

# ---------------------------------------------------------------- GPU

gpu_facts() {
	if [ -n "${HYPRQS_DETECT_GPU:-}" ]; then
		cat "$HYPRQS_DETECT_GPU"
	elif [ -n "$prefix" ]; then
		HYPRQS_SYSFS="$prefix/sys" sh "$script_dir/detect-gpu.sh"
	else
		sh "$script_dir/detect-gpu.sh"
	fi
}

fact() {
	printf '%s\n' "$facts" | sed -n "s/^$1=//p" | head -n 1
}

# gpu.primary from the user config.json: jq if present, else a plain match.
config_primary() {
	[ -f "$user_cfg" ] || return 0
	if command -v jq >/dev/null 2>&1; then
		jq -r '(.gpu.primary // empty) | strings' "$user_cfg" 2>/dev/null || true
	else
		sed -n 's/.*"primary"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$user_cfg" | head -n 1
	fi
}

# AQ_DRM_DEVICES value or empty: primary card first, then other cards
# that have a connected output.
aq_devices() {
	addr=$1
	case $addr in
	[0-9a-fA-F][0-9a-fA-F]:*) addr="0000:$addr" ;;
	esac
	link="$prefix/dev/dri/by-path/pci-$addr-card"
	[ -e "$link" ] || return 0
	dev=$(readlink -f "$link" 2>/dev/null) || return 0
	[ -e "$dev" ] || return 0
	if [ -n "$prefix" ]; then
		p=$(cd -P "$prefix" && pwd -P)
		dev=${dev#"$p"}
	fi
	first=${dev##*/}
	case $first in card[0-9]*) ;; *) return 0 ;; esac
	list="/dev/dri/$first"
	seen=" $first "
	for st in "$prefix"/sys/class/drm/card*-*/status; do
		[ -f "$st" ] || continue
		[ "$(cat "$st")" = connected ] || continue
		conn=${st%/status}
		conn=${conn##*/}
		card=${conn%%-*}
		case $seen in *" $card "*) continue ;; esac
		seen="$seen$card "
		list="$list:/dev/dri/$card"
	done
	printf '%s' "$list"
}

gpu_content() {
	if [ "$dry" = 1 ]; then
		# A dry-run must survive detect-gpu.sh failing (e.g. a sparse PATH
		# without sort or lspci, D0164 1a); the preview then shows an
		# unknown vendor. A real run must not swallow GPU errors.
		facts=$(gpu_facts) ||
			warn "detect-gpu.sh could not run; GPU preview shows unknown vendor"
	else
		facts=$(gpu_facts)
	fi
	vendor=$(fact primary_vendor)
	out="-- Generated by scripts/install.sh from detect-gpu.sh output. Do not edit."
	out="$out$nl-- Refresh after a hardware change: scripts/install.sh --regen-gpu"
	out="$out$nl-- Primary GPU vendor: ${vendor:-unknown}"
	if [ "$vendor" = nvidia ]; then
		out="$out${nl}hl.env(\"LIBVA_DRIVER_NAME\", \"nvidia\")"
		out="$out${nl}hl.env(\"__GLX_VENDOR_LIBRARY_NAME\", \"nvidia\")"
		if [ "$(fact nvidia_vaapi)" = yes ]; then
			out="$out${nl}hl.env(\"NVD_BACKEND\", \"direct\")"
		fi
		if [ "$(fact nvidia_modeset)" != Y ]; then
			warn "nvidia_drm modeset is not Y; set kernel parameter nvidia_drm.modeset=1"
		fi
	fi
	want=$(config_primary)
	if [ -n "$want" ]; then
		aq=$(aq_devices "$want")
		if [ -n "$aq" ]; then
			out="$out${nl}hl.env(\"AQ_DRM_DEVICES\", \"$aq\")"
		else
			warn "gpu.primary '$want' does not resolve to a DRM card; AQ_DRM_DEVICES not set"
		fi
	fi
	printf '%s' "$out"
}

write_gpu() {
	content=$(gpu_content)
	if [ ! -d "$gen_dir" ] && [ "$dry" = 0 ]; then
		do_mkdir "$gen_dir"
	fi
	write_file "$gpu_file" "$content" || say "unchanged $gpu_file"
}

# ---------------------------------------------------------------- manifest

m_stub=""
m_backup=null
m_created=""
m_valid=0
if [ -f "$manifest" ]; then
	m_stub=$(sed -n 's/^  "stub": \(.*\),$/\1/p' "$manifest" | head -n 1)
	b=$(sed -n 's/^  "backup": \(.*\),$/\1/p' "$manifest" | head -n 1)
	m_created=$(sed -n '/^  "created": \[$/,/^  \]/p' "$manifest" |
		sed '1d;$d' | sed 's/^ *//; s/,$//')
	if [ -n "$m_stub" ] && [ -n "$b" ]; then
		m_valid=1
		m_backup=$b
	else
		warn "manifest $manifest not recognised; treating as a fresh install"
		m_created=""
	fi
fi

# ---------------------------------------------------------------- regen only

if [ "$regen" = 1 ]; then
	if [ "$m_valid" != 1 ]; then
		echo "install: not installed (no manifest); run install.sh first" >&2
		exit 1
	fi
	write_gpu
	exit 0
fi

# ---------------------------------------------------------------- install

if ! check_deps; then
	if [ "$dry" = 1 ]; then
		say "[dry-run] a real run would stop here (exit 1)"
	else
		exit 1
	fi
fi

if [ ! -f "$root/hypr/hyprland.lua" ]; then
	warn "$root/hypr/hyprland.lua not found; the stub will point at it anyway"
fi

created=""
add_created() {
	e="\"$(json_esc "$1")\""
	printf '%s\n' "$m_created" | grep -Fxq -- "$e" && return 0
	printf '%s\n' "$created" | grep -Fxq -- "$e" && return 0
	created="$created$nl$e"
}

# Backup.
stub_raw="\"$(json_esc "$stub")\""
backup_new=""
if [ -e "$hypr_dir" ] || [ -L "$hypr_dir" ]; then
	if [ "$m_valid" = 1 ] && [ "$m_stub" = "$stub_raw" ]; then
		:
	else
		# D0164 3b: a second backup would be untracked, so uninstall could
		# not restore it. Refuse before any write; dry-run only reports.
		if [ "$m_valid" = 1 ] && [ "$m_backup" != null ]; then
			warn "unclaimed $hypr_dir but the manifest already records backup $m_backup"
			warn "moving it would leave a second backup that uninstall cannot restore"
			if [ "$dry" = 1 ]; then
				say "[dry-run] a real run would refuse here (exit 1); nothing changed"
				exit 0
			fi
			echo "install: refusing to move $hypr_dir; resolve the recorded backup $m_backup first" >&2
			exit 1
		fi
		ts=$(date +%Y%m%d-%H%M%S)
		backup_new="$cfg/hypr.hyprqs-backup-$ts"
		i=1
		while [ -e "$backup_new" ] || [ -L "$backup_new" ]; do
			backup_new="$cfg/hypr.hyprqs-backup-$ts-$i"
			i=$((i + 1))
		done
		warn "moving $hypr_dir on a running Hyprland triggers autoreload into the new stub"
		if [ "$dry" = 1 ]; then
			say "[dry-run] would move $hypr_dir to $backup_new (unread)"
		else
			mv -- "$hypr_dir" "$backup_new"
			say "moved $hypr_dir to $backup_new (unread)"
		fi
	fi
fi

if [ -n "$backup_new" ] || [ ! -d "$hypr_dir" ]; then
	[ -d "$cfg" ] || do_mkdir "$cfg"
	if [ "$dry" = 1 ]; then
		say "[dry-run] would create dir $hypr_dir"
	else
		mkdir "$hypr_dir"
		say "created dir $hypr_dir"
	fi
	add_created "$hypr_dir"
fi

# Stub.
stub_existed=0
[ -e "$stub" ] && stub_existed=1
[ -n "$backup_new" ] && stub_existed=0
stub_content="-- hyprqs entry stub, written by scripts/install.sh. Re-run it to change the root.
HYPRQS_ROOT = \"$root\"
dofile(HYPRQS_ROOT .. \"/hypr/hyprland.lua\")"
# Compare with the existing stub only when the manifest claims it and no
# backup is pending; otherwise the file belongs to the user and is not read.
stub_mode=nocompare
if [ -z "$backup_new" ] && [ "$m_valid" = 1 ] && [ "$m_stub" = "$stub_raw" ]; then
	stub_mode=compare
fi
write_file "$stub" "$stub_content" "$stub_mode" || say "unchanged $stub"
[ "$stub_existed" = 1 ] || add_created "$stub"

# User config dir.
[ -d "$qs_dir" ] || do_mkdir "$qs_dir"
if [ -e "$user_cfg" ] || [ -L "$user_cfg" ]; then
	say "kept $user_cfg"
else
	if [ "$dry" = 1 ]; then
		say "[dry-run] would write $user_cfg as {}"
	else
		printf '{}\n' >"$user_cfg"
		say "wrote $user_cfg"
	fi
	add_created "$user_cfg"
fi
[ -d "$gen_dir" ] || do_mkdir "$gen_dir"

# GPU rules: first install only; --regen-gpu refreshes.
if [ -e "$gpu_file" ]; then
	say "kept $gpu_file (refresh with --regen-gpu)"
else
	write_gpu
	add_created "$gpu_file"
fi

# Manifest: keep backup and created from the first run. A backup_new here is
# always unrecorded (conflicts with a recorded backup abort before any write).
backup=$m_backup
if [ -n "$backup_new" ]; then
	backup="\"$(json_esc "$backup_new")\""
fi
all=$(printf '%s\n%s\n' "$m_created" "$created" | sed '/^$/d')
if [ -z "$all" ]; then
	created_json='  "created": [],'
else
	items=$(printf '%s\n' "$all" | sed 's/^/    /; $!s/$/,/')
	created_json="  \"created\": [$nl$items$nl  ],"
fi
body="{
  \"version\": 1,
  \"root\": \"$(json_esc "$root")\",
  \"stub\": $stub_raw,
  \"backup\": $backup,
$created_json"

old_body=""
[ -f "$manifest" ] && old_body=$(grep -v '^  "time": ' "$manifest" | sed '$d')
if [ "$old_body" = "$body" ]; then
	say "unchanged $manifest"
else
	[ -d "$state_dir" ] || do_mkdir "$state_dir"
	now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
	write_file "$manifest" "$body$nl  \"time\": \"$now\"$nl}" || true
fi

if [ "$dry" = 1 ]; then
	say "[dry-run] nothing was changed"
else
	say "done"
fi
exit 0
