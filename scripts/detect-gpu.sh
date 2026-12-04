#!/bin/sh
# Print GPUs, their connected outputs and the output-driving primary GPU
# as key=value lines. Read-only: writes nothing but stdout.
# Test overrides: HYPRQS_SYSFS (default /sys), HYPRQS_LSPCI (default lspci).
set -eu

SYSFS=${HYPRQS_SYSFS:-/sys}
LSPCI=${HYPRQS_LSPCI:-lspci}
DRM="$SYSFS/class/drm"

vendor_name() {
	case $1 in
		10de | 0x10de) echo nvidia ;;
		1002 | 0x1002) echo amd ;;
		8086 | 0x8086) echo intel ;;
		*) echo other ;;
	esac
}

# Physical path of a symlinked directory, POSIX only.
resolve_dir() {
	(cd -P "$1" 2>/dev/null && pwd -P) || return 1
}

# GPU list as "pci vendorid" lines, in bus order.
list_gpus() {
	out=""
	if command -v "$LSPCI" >/dev/null 2>&1; then
		out=$("$LSPCI" -D -n -d ::03xx 2>/dev/null) || out=""
		out=$(printf '%s\n' "$out" | while read -r addr _ ids _; do
			[ -n "${addr:-}" ] || continue
			echo "$addr ${ids%%:*}"
		done)
	fi
	if [ -n "$out" ]; then
		printf '%s\n' "$out"
		return 0
	fi
	# Fallback (lspci missing, failing or empty): vendor files under DRM card device dirs.
	for card in "$DRM"/card*; do
		case ${card##*/} in *-*) continue ;; esac
		[ -e "$card/device/vendor" ] || continue
		dev=$(resolve_dir "$card/device") || continue
		echo "${dev##*/} $(cat "$card/device/vendor")"
	done | sort -u
}

# DRM card dir (cardN) whose device resolves to the given PCI address.
card_for() {
	for card in "$DRM"/card*; do
		case ${card##*/} in *-*) continue ;; esac
		dev=$(resolve_dir "$card/device") || continue
		if [ "${dev##*/}" = "$1" ]; then
			echo "$card"
			return 0
		fi
	done
	return 1
}

gpus=$(list_gpus)
if [ -z "$gpus" ]; then
	echo "gpu_count=0"
	exit 0
fi

n=0
lines=""
first_conn=""
boot_conn=""
boot_any=""
vendors=""
nl='
'

while read -r addr vid; do
	vendor=$(vendor_name "$vid")
	driver=none
	conn=0
	boot=0
	devdir=""
	if card=$(card_for "$addr"); then
		devdir="$card/device"
		for st in "$card"-*/status; do
			[ -f "$st" ] || continue
			if [ "$(cat "$st")" = connected ]; then
				conn=$((conn + 1))
			fi
		done
	elif [ -d "$SYSFS/bus/pci/devices/$addr" ]; then
		devdir="$SYSFS/bus/pci/devices/$addr"
	fi
	if [ -n "$devdir" ]; then
		if drv=$(resolve_dir "$devdir/driver"); then
			driver=${drv##*/}
		fi
		if [ -f "$devdir/boot_vga" ] && [ "$(cat "$devdir/boot_vga")" = 1 ]; then
			boot=1
		fi
	fi

	lines="$lines${nl}gpu${n}_vendor=$vendor${nl}gpu${n}_pci=$addr"
	lines="$lines${nl}gpu${n}_driver=$driver${nl}gpu${n}_connected_outputs=$conn"
	vendors="$vendors $n=$vendor "

	if [ "$conn" -gt 0 ] && [ -z "$first_conn" ]; then
		first_conn=$n
	fi
	if [ "$conn" -gt 0 ] && [ "$boot" = 1 ] && [ -z "$boot_conn" ]; then
		boot_conn=$n
	fi
	if [ "$boot" = 1 ] && [ -z "$boot_any" ]; then
		boot_any=$n
	fi
	n=$((n + 1))
done <<EOF
$gpus
EOF

# Primary: connected GPU (boot_vga wins among several), else boot_vga, else 0.
if [ -n "$boot_conn" ]; then
	primary=$boot_conn
elif [ -n "$first_conn" ]; then
	primary=$first_conn
elif [ -n "$boot_any" ]; then
	primary=$boot_any
else
	primary=0
fi
primary_vendor=${vendors#*" $primary="}
primary_vendor=${primary_vendor%% *}

modeset_file="$SYSFS/module/nvidia_drm/parameters/modeset"
nvidia_modeset=unknown
if [ -f "$modeset_file" ] && [ -r "$modeset_file" ]; then
	case $(cat "$modeset_file" 2>/dev/null || true) in
		Y*) nvidia_modeset=Y ;;
		N*) nvidia_modeset=N ;;
	esac
fi

# Presence checks only; the driver is never executed.
nvidia_vaapi=no
if command -v nvidia-vaapi-driver >/dev/null 2>&1; then
	nvidia_vaapi=yes
else
	for d in /usr/lib /usr/lib64 /usr/lib/dri /usr/lib/x86_64-linux-gnu/dri; do
		if [ -e "$d/nvidia_drv_video.so" ]; then
			nvidia_vaapi=yes
			break
		fi
	done
fi

echo "gpu_count=$n"
printf '%s\n' "${lines#"$nl"}"
echo "primary=$primary"
echo "primary_vendor=$primary_vendor"
echo "nvidia_modeset=$nvidia_modeset"
echo "nvidia_vaapi=$nvidia_vaapi"
