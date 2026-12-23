#!/bin/sh
# Install the hyprqs Hyprland entry stub, user config and generated GPU rules.
# Usage: install.sh [--root PATH] [--regen-gpu] [--dry-run]
# Never installs packages. In an existing ~/.config/hypr only the first line
# of hyprland.lua is read: without the stub marker the dir is the user's and
# is moved unread to a backup dir recorded in the manifest.
# A real run locks the state dir. A manifest that is not recognised, or a
# config dir that moved away from its backup, is refused before any write.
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
check_cntrl() {
	case $1 in
	*[[:cntrl:]]*)
		echo "install: refusing: the HOME or XDG_* derived directory contains a control character" >&2
		exit 1
		;;
	esac
}
check_cntrl "$cfg"
check_cntrl "$state"

# Physical form of dir $1, which may not exist yet. An X is appended so a
# trailing newline survives. Fails on a dangling link, or . and .. in the
# missing part.
physdir() {
	p=$1
	case $p in /*) ;; *) p=$PWD/$p ;; esac
	rest=""
	while :; do
		while [ "$p" != / ] && [ "${p%/}" != "$p" ]; do p=${p%/}; done
		[ ! -d "$p" ] || break
		[ ! -L "$p" ] || [ -e "$p" ] || return 1
		case ${p##*/} in . | ..) return 1 ;; esac
		rest="/${p##*/}$rest"
		p=${p%/*}
		p=${p:-/}
	done
	real=$(cd -P -- "$p" && pwd -P && printf X) || return 1
	real=${real%X}
	real=${real%"$nl"}
	[ -z "$rest" ] || real=${real%/}$rest
	printf '%sX' "$real"
}

# Use physical dirs, so stub, backup and "created" name the real tree.
resolve() {
	if ! r=$(physdir "$1"); then
		echo "install: refusing: cannot resolve $1 (dangling symlink, or . or .. in a missing part)" >&2
		exit 1
	fi
	r=${r%X}
	check_cntrl "$r"
}
resolve "$cfg"
cfg=$r
# The state dir as given, for the walk below.
state_given=$state
case $state_given in /*) ;; *) state_given=$PWD/$state_given ;; esac
state_given=$state_given/hyprqs
resolve "$state"
state=$r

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
# $4 = temp file (default: next to $1).
# Returns 0 if written (or would be), 1 if unchanged. A failed write exits:
# callers use "||", which switches set -e off in here.
write_file() {
	if [ "${3:-}" != nocompare ] && [ -f "$1" ] && [ ! -L "$1" ] &&
		[ "$(cat "$1")" = "$2" ]; then
		return 1
	fi
	if [ "$dry" = 1 ]; then
		say "[dry-run] would write $1"
	else
		tmp=${4:-$1.hyprqs-tmp.$$}
		if ! { printf '%s\n' "$2" >"$tmp" && mv -f "$tmp" "$1"; }; then
			echo "install: could not write $1" >&2
			exit 1
		fi
		say "wrote $1"
	fi
	return 0
}

json_esc() {
	printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

# A quoted JSON string back to the path; only \\ and \" are ever written.
json_dec() {
	printf '%s' "$1" | sed 's/^"//; s/"$//; s/\\\(["\\]\)/\1/g'
}

# True if $1 is our stub. Only its first line is read (D0193).
ours() {
	[ -f "$1" ] && [ ! -L "$1" ] && [ -r "$1" ] || return 1
	first=""
	IFS= read -r first <"$1" || :
	case $first in
	'-- hyprqs entry stub'*) return 0 ;;
	esac
	return 1
}

# True if $1 is a listable dir with no entries. Names only, nothing is read.
empty_dir() {
	[ -d "$1" ] && [ ! -L "$1" ] && [ -r "$1" ] && [ -x "$1" ] || return 1
	for entry in "$1"/* "$1"/.[!.]* "$1"/..?*; do
		[ ! -e "$entry" ] && [ ! -L "$entry" ] || return 1
	done
}

# False if a missing $1 may only be hidden by an unsearchable parent.
really_gone() {
	[ ! -e "$1" ] && [ ! -L "$1" ] || return 1
	up=$(dirname -- "$1")
	while [ ! -e "$up" ] && [ "$up" != / ]; do
		up=$(dirname -- "$up")
	done
	[ ! -d "$up" ] || [ -x "$up" ]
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

# ---------------------------------------------------------------- deps
if [ "$regen" != 1 ] && ! check_deps; then
	if [ "$dry" = 1 ]; then
		say "[dry-run] a real run would stop here (exit 1)"
	else
		exit 1
	fi
fi
# A refusal: exit 1, or in a dry-run only report it. Nothing is changed.
refuse() {
	warn "$1"
	if [ "$dry" = 1 ]; then
		echo "install: [dry-run] a real run would refuse here (exit 1); nothing changed" >&2
		exit 0
	fi
	echo "install: refusing; nothing changed" >&2
	exit 1
}
not_installed() {
	echo "install: not installed (no manifest); run install.sh first" >&2
	exit 1
}
# ---------------------------------------------------------------- state dir
# A state dir inside hypr/ would move to the backup with its manifest.
state_real=$state_dir
if r=$(physdir "$state_dir"); then state_real=${r%X}; fi
hypr_real=$hypr_dir
if r=$(physdir "$hypr_dir"); then hypr_real=${r%X}; fi
for s in "$state_dir" "$state_real"; do
	for h in "$hypr_dir" "$hypr_real"; do
		case $s/ in
		"${h%/}"/*) refuse "the state dir $state_real is inside $hypr_dir; set XDG_STATE_HOME to a dir outside it" ;;
		esac
	done
done
# Resolve path $1 one component at a time. Fails if any step is at or in
# hypr/ (a link there is gone after the move), or after too many links.
avoids_hypr() {
	rest=$1
	cur=""
	links=0
	while [ -n "$rest" ]; do
		comp=${rest%%/*}
		case $rest in
		*/*) rest=${rest#*/} ;;
		*) rest="" ;;
		esac
		case $comp in
		'' | .) continue ;;
		..)
			cur=${cur%/*}
			next=$cur
			;;
		*) next=$cur/$comp ;;
		esac
		for h in "$hypr_dir" "$hypr_real"; do
			case $next/ in
			"${h%/}"/*) return 1 ;;
			esac
		done
		if [ "$comp" != .. ] && [ -L "$next" ]; then
			links=$((links + 1))
			[ "$links" -le 40 ] || return 1
			link=$(readlink -- "$next" && printf X) || return 1
			link=${link%X}
			link=${link%"$nl"}
			case $link in /*) cur="" ;; esac
			rest=$link/$rest
		else
			cur=$next
		fi
	done
}
avoids_hypr "$state_given" ||
	refuse "the path to the state dir $state_real runs through $hypr_dir; set XDG_STATE_HOME to a path outside it"

# ---------------------------------------------------------------- lock
# The same lock as uninstall.sh: the state dir itself, held to the end.
if [ -d "$state_dir" ]; then
	[ -r "$state_dir" ] && [ -x "$state_dir" ] || refuse "cannot read $state_dir"
else
	really_gone "$state_dir" || [ -e "$state_dir" ] || [ -L "$state_dir" ] ||
		refuse "cannot access $state_dir"
	[ "$regen" != 1 ] || not_installed
fi
if [ "$dry" = 0 ]; then
	if command -v flock >/dev/null 2>&1; then
		[ -d "$state_dir" ] || do_mkdir "$state_dir"
		exec 9<"$state_dir"
		flock -n 9 || {
			echo "install: another install or uninstall is running (lock on $state_dir); nothing changed" >&2
			exit 1
		}
		# The dir may have been removed or recreated between open and lock.
		# The comparison is skipped if stat or /proc cannot tell.
		if [ ! -d "$state_dir" ] ||
			{ now=$(stat -L -c %d:%i -- "$state_dir" 2>/dev/null) &&
				held=$(stat -L -c %d:%i /proc/self/fd/9 2>/dev/null) &&
				[ "$now" != "$held" ]; }; then
			echo "install: $state_dir was replaced; nothing changed, run again" >&2
			exit 1
		fi
	else
		warn "flock not found; do not run install or uninstall twice at once"
	fi
fi
# ---------------------------------------------------------------- manifest
# True only for the exact shape that install.sh and the checkpoint in
# uninstall.sh write (same rules as parse_awk there).
manifest_shape() {
	LC_ALL=C awk '
		function fail() { bad = 1; exit 1 }
		# A JSON string literal; only \\ and \" are ever written.
		function str(s,    i, n, c) {
			n = length(s)
			if (n < 2 || substr(s, 1, 1) != "\"" || substr(s, n, 1) != "\"") fail()
			for (i = 2; i < n; i++) {
				c = substr(s, i, 1)
				if (c == "\"") fail()
				if (c == "\\") {
					c = substr(s, ++i, 1)
					if (i >= n || (c != "\\" && c != "\"")) fail()
				}
			}
		}
		function value(key,    head) {
			head = "  \"" key "\": "
			if (index($0, head) != 1 || substr($0, length($0), 1) != ",") fail()
			return substr($0, length(head) + 1, length($0) - length(head) - 1)
		}
		/[[:cntrl:]]/ { fail() }
		step == 0 { if ($0 != "{") fail(); step = 1; next }
		step == 1 { if ($0 != "  \"version\": 1,") fail(); step = 2; next }
		step == 2 { str(value("root")); step = 3; next }
		step == 3 { str(value("stub")); step = 4; next }
		step == 4 {
			v = value("backup")
			if (v != "null") str(v)
			step = 5; next
		}
		step == 5 {
			if ($0 == "  \"created\": [],") step = 7
			else if ($0 == "  \"created\": [") { step = 6; more = 1 }
			else fail()
			next
		}
		step == 6 {
			if ($0 == "  ],") { if (more) fail(); step = 7; next }
			if (!more || substr($0, 1, 4) != "    ") fail()
			v = substr($0, 5)
			more = 0
			if (substr(v, length(v), 1) == ",") { more = 1; v = substr(v, 1, length(v) - 1) }
			str(v)
			next
		}
		step == 7 {
			if (index($0, "  \"time\": ") != 1) fail()
			str(substr($0, 11)); step = 8; next
		}
		step == 8 { if ($0 != "}") fail(); step = 9; next }
		{ fail() }
		END { if (bad || step != 9) exit 1 }
	' "$manifest"
}
m_stub=""
m_backup=null
m_created=""
m_valid=0
if [ -e "$manifest" ] || [ -L "$manifest" ]; then
	{ [ ! -L "$manifest" ] && [ -f "$manifest" ] && [ -r "$manifest" ] &&
		manifest_shape; } ||
		refuse "manifest $manifest is not a readable regular file or is not recognised"
	m_stub=$(sed -n 's/^  "stub": \(.*\),$/\1/p' "$manifest")
	m_backup=$(sed -n 's/^  "backup": \(.*\),$/\1/p' "$manifest")
	m_created=$(sed -n '/^  "created": \[$/,/^  \]/p' "$manifest" |
		sed '1d;$d' | sed 's/^ *//; s/,$//')
	m_valid=1
fi
# A recorded backup that is gone because the config dir moved (D0197 1).
if [ "$m_backup" != null ]; then
	old_backup=$(json_dec "$m_backup")
	if really_gone "$old_backup"; then
		found="$cfg/${old_backup##*/}"
		old_dir=$(dirname -- "$old_backup")
		if [ -e "$found" ] || [ -L "$found" ]; then
			refuse "recorded backup $old_backup is missing, but $found exists; move the config dir back to $old_dir and run again"
		elif [ ! -d "$old_dir" ]; then
			refuse "recorded backup $old_backup is missing and its dir is gone (current config dir: $cfg); move the config dir back to $old_dir and run again; if the backup is gone for good, create $old_dir empty, then run again"
		fi
		warn "recorded backup $old_backup is missing"
	fi
fi
# ---------------------------------------------------------------- regen only
if [ "$regen" = 1 ]; then
	[ "$m_valid" = 1 ] || not_installed
	write_gpu
	exit 0
fi
# ---------------------------------------------------------------- install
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

# Backup decision; nothing is changed until the manifest is written. hypr/ is
# the user's unless it holds our stub, is absent, or is an empty dir left by a
# recorded install.
stub_raw="\"$(json_esc "$stub")\""
backup_new=""
if ours "$stub" || { [ ! -e "$hypr_dir" ] && [ ! -L "$hypr_dir" ]; } ||
	{ [ "$m_valid" = 1 ] && empty_dir "$hypr_dir"; }; then
	:
else
	# D0164 3b: a second backup would be untracked, so uninstall could not
	# restore it. Refuse before any write; dry-run only reports.
	if [ "$m_valid" = 1 ] && [ "$m_backup" != null ]; then
		old_backup=$(json_dec "$m_backup")
		if ! really_gone "$old_backup"; then
			warn "$hypr_dir is not ours but the manifest already records backup $old_backup"
			warn "moving it would leave a second backup that uninstall cannot restore"
			if [ "$dry" = 1 ]; then
				say "[dry-run] a real run would refuse here (exit 1); nothing changed"
				exit 0
			fi
			echo "install: refusing to move $hypr_dir; resolve the recorded backup $old_backup first" >&2
			exit 1
		fi
	fi
	ts=$(date +%Y%m%d-%H%M%S)
	backup_new="$cfg/hypr.hyprqs-backup-$ts"
	i=1
	while [ -e "$backup_new" ] || [ -L "$backup_new" ]; do
		backup_new="$cfg/hypr.hyprqs-backup-$ts-$i"
		i=$((i + 1))
	done
fi

# Plan "created": only paths that do not exist yet (after the backup move) or
# that the previous manifest listed.
if [ -n "$backup_new" ] || [ ! -d "$hypr_dir" ]; then
	add_created "$hypr_dir"
fi
if [ -n "$backup_new" ] || [ ! -e "$stub" ]; then
	add_created "$stub"
fi
[ -e "$user_cfg" ] || [ -L "$user_cfg" ] || add_created "$user_cfg"
[ -e "$gpu_file" ] || add_created "$gpu_file"

# Manifest first, so that a kill at any later point loses nothing: a rerun or
# an uninstall knows the backup and what may have been created. Keep backup and
# created from earlier runs; a backup_new replaces only a backup that is gone.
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

if [ -n "$backup_new" ]; then
	warn "moving $hypr_dir on a running Hyprland triggers autoreload into the new stub"
	if [ "$dry" = 1 ]; then
		say "[dry-run] would move $hypr_dir to $backup_new (unread)"
	else
		mv -- "$hypr_dir" "$backup_new"
		say "moved $hypr_dir to $backup_new (unread)"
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
fi

# Stub.
stub_content="-- hyprqs entry stub for $root, written by scripts/install.sh. Re-run it to change the root.
HYPRQS_ROOT = \"$root\"
dofile(HYPRQS_ROOT .. \"/hypr/hyprland.lua\")"
# Compare with the existing stub only when it is ours, the manifest claims it
# and no backup is pending. Only its first line, which holds the root, is read.
stub_same=0
if [ -z "$backup_new" ] && [ "$m_valid" = 1 ] && [ "$m_stub" = "$stub_raw" ] &&
	ours "$stub"; then
	line=""
	IFS= read -r line <"$stub" || :
	[ "$line" != "${stub_content%%"$nl"*}" ] || stub_same=1
fi
# The temp file stays outside hypr/: left there by a kill, it would make the
# dir look like the user's.
if [ "$stub_same" = 1 ]; then
	say "unchanged $stub"
else
	write_file "$stub" "$stub_content" nocompare "$cfg/.hyprqs-stub-tmp.$$" || :
fi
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
fi
[ -d "$gen_dir" ] || do_mkdir "$gen_dir"

# GPU rules: first install only; --regen-gpu refreshes.
if [ -e "$gpu_file" ]; then
	say "kept $gpu_file (refresh with --regen-gpu)"
else
	write_gpu
fi

if [ "$dry" = 1 ]; then
	say "[dry-run] nothing was changed"
else
	say "done"
fi
exit 0
