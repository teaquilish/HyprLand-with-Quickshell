#!/bin/sh
# Undo what install.sh did, using only its manifest.
# Usage: uninstall.sh [--dry-run]
# Removes only the paths listed in "created" and moves the recorded backup
# back. Reads only the first line of a hyprland.lua listed in "created", to
# check the stub marker; never reads the backup or lists either dir.
# A failed step keeps the manifest, so a second run can finish the job.
# A config dir that moved away from its backup is refused before any change.
set -eu

dry=0
while [ $# -gt 0 ]; do
	case "$1" in
	--dry-run)
		dry=1
		shift
		;;
	*)
		echo "usage: uninstall.sh [--dry-run]" >&2
		exit 1
		;;
	esac
done

nl='
'

say() { printf 'uninstall: %s\n' "$*"; }
warn() { printf 'uninstall: warning: %s\n' "$*" >&2; }
die() {
	printf 'uninstall: %s\n' "$*" >&2
	exit 1
}

[ -n "${HOME:-}" ] || die "HOME is not set"
cfg=${XDG_CONFIG_HOME:-$HOME/.config}
state=${XDG_STATE_HOME:-$HOME/.local/state}
cache=${XDG_CACHE_HOME:-$HOME/.cache}
data=${XDG_DATA_HOME:-$HOME/.local/share}
for d in "$HOME" "$cfg" "$state" "$cache" "$data"; do
	case $d in
	*[[:cntrl:]]*) die "refusing: the HOME or XDG_* derived directory contains a control character" ;;
	esac
done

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

# install.sh records physical paths, so the state dir is resolved too.
resolved=$(physdir "$state") ||
	die "refusing: cannot resolve $state (dangling symlink, or . or .. in a missing part)"
state_dir="${resolved%X}/hyprqs"
case $state_dir in
*[[:cntrl:]]*) die "refusing: the state directory contains a control character" ;;
esac
manifest="$state_dir/install.json"
tmp=""

nothing_to_do() {
	[ -e "$manifest" ] || [ -L "$manifest" ] || {
		say "nothing to do"
		exit 0
	}
}
nothing_to_do

# One run at a time: lock the state dir itself, so no lock file is left.
if command -v flock >/dev/null 2>&1; then
	[ -r "$state_dir" ] || die "cannot read $state_dir; nothing changed"
	exec 9<"$state_dir"
	flock -n 9 || die "another install or uninstall is running (lock on $state_dir); nothing changed"
	nothing_to_do
	# The dir may have been recreated between open and lock. Skipped if
	# stat or /proc cannot tell.
	if now=$(stat -L -c %d:%i -- "$state_dir" 2>/dev/null) &&
		held=$(stat -L -c %d:%i /proc/self/fd/9 2>/dev/null) &&
		[ "$now" != "$held" ]; then
		die "$state_dir was replaced; nothing changed, run again"
	fi
else
	warn "flock not found; do not run install or uninstall twice at once"
fi

# ---------------------------------------------------------------- parse
# Both parsers print one line per value:
# R<root>, S<stub>, N or B<backup>, C<created>, T<time>.

parse_jq() {
	jq -rs '
		def bad: error("bad manifest");
		def str: if type == "string" and (test("[[:cntrl:]\ufffd]") | not)
			then . else bad end;
		(if length == 1 then .[0] else bad end)
		| (if type == "object" and .version == 1 and has("backup")
			and (.created | type) == "array" then . else bad end)
		| "R" + (.root | str),
		  "S" + (.stub | str),
		  (if .backup == null then "N" else "B" + (.backup | str) end),
		  (.created[] | "C" + str),
		  "T" + (.time | str)
	' "$manifest" 2>/dev/null
}

# Fallback for the exact shape install.sh writes; anything else is refused.
parse_awk() {
	LC_ALL=C awk '
		function fail() { bad = 1; exit 1 }
		# Decode a JSON string literal; only \\ and \" are ever written.
		function dec(s,    out, i, n, c) {
			n = length(s)
			if (n < 2 || substr(s, 1, 1) != "\"" || substr(s, n, 1) != "\"") fail()
			out = ""
			for (i = 2; i < n; i++) {
				c = substr(s, i, 1)
				if (c == "\"") fail()
				if (c == "\\") {
					c = substr(s, ++i, 1)
					if (i >= n || (c != "\\" && c != "\"")) fail()
				}
				out = out c
			}
			return out
		}
		function value(key,    head) {
			head = "  \"" key "\": "
			if (index($0, head) != 1 || substr($0, length($0), 1) != ",") fail()
			return substr($0, length(head) + 1, length($0) - length(head) - 1)
		}
		/[[:cntrl:]]/ { fail() }
		step == 0 { if ($0 != "{") fail(); step = 1; next }
		step == 1 { if ($0 != "  \"version\": 1,") fail(); step = 2; next }
		step == 2 { print "R" dec(value("root")); step = 3; next }
		step == 3 { print "S" dec(value("stub")); step = 4; next }
		step == 4 {
			v = value("backup")
			if (v == "null") print "N"; else print "B" dec(v)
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
			print "C" dec(v)
			next
		}
		step == 7 {
			if (index($0, "  \"time\": ") != 1) fail()
			print "T" dec(substr($0, 11)); step = 8; next
		}
		step == 8 { if ($0 != "}") fail(); step = 9; next }
		{ fail() }
		END { if (bad || step != 9) exit 1 }
	' "$manifest"
}

malformed="refusing: manifest $manifest is malformed; nothing changed"
# A manifest that is not a regular file: a dry-run only reports the refusal.
unfit() {
	[ "$dry" = 1 ] || die "$1"
	warn "$1"
	say "[dry-run] a real run would refuse here (exit 1); nothing changed"
	exit 0
}
[ ! -L "$manifest" ] || unfit "refusing: manifest $manifest is a symlink; nothing changed"
[ -f "$manifest" ] || unfit "$malformed"
if command -v jq >/dev/null 2>&1; then
	parsed=$(parse_jq) || die "$malformed"
else
	parsed=$(parse_awk) || die "$malformed"
fi

# ---------------------------------------------------------------- validate
# Every path is checked before the first change.
# True if $1 or any dir above it is a symlink.
is_linked() {
	cur=$1
	while [ "$cur" != / ] && [ "$cur" != . ]; do
		[ ! -L "$cur" ] || return 0
		cur=$(dirname -- "$cur")
	done
	return 1
}

norm() {
	printf '%s' "$1" | sed 's|//*|/|g; s|\(.\)/$|\1|'
}

# The allowed base dirs, physically.
roots=""
for d in "$HOME" "$cfg" "$state" "$cache" "$data" "$HOME/.config" \
	"$HOME/.local/state" "$HOME/.cache" "$HOME/.local/share"; do
	if resolved=$(physdir "$d"); then
		roots="$roots$(norm "${resolved%X}")$nl"
	fi
done
refuse() {
	die "refusing: manifest $1 entry is $2; nothing changed"
}

# $1 = manifest key, $2 = path. Leaves the normalised path in $checked.
check_path() {
	case $2 in
	'') refuse "$1" "empty" ;;
	/*) ;;
	*) refuse "$1" "a relative path" ;;
	esac
	case $2 in
	*/./* | */../* | */. | */..) refuse "$1" "a path with a . or .. component" ;;
	esac
	checked=$(norm "$2")
	[ "$checked" != / ] || refuse "$1" "the filesystem root"
	inside=0
	while IFS= read -r base; do
		case $base in '' | /) continue ;; esac
		[ "$checked" != "$base" ] || refuse "$1" "HOME or an XDG base directory itself"
		case $checked in
		"$base"/*) inside=1 ;;
		esac
	done <<EOF
$roots
EOF
	[ "$inside" = 1 ] || refuse "$1" "outside HOME and the XDG directories"
}

root=""
stub=""
backup=""
backup_raw=""
time=""
has_backup=0
created=""
while IFS= read -r line; do
	value=${line#?}
	case $line in
	R*) root=$value ;;
	S*) stub=$value ;;
	T*) time=$value ;;
	B*)
		check_path backup "$value"
		backup=$checked
		backup_raw=$value
		has_backup=1
		;;
	C*)
		check_path created "$value"
		created="$created$checked$nl"
		;;
	esac
done <<EOF
$parsed
EOF

# The backup goes back next to where it is, under the name of the stub's dir.
# The two dirs differ if install was run again after the config dir moved.
stub_dir=""
target=""
if [ "$has_backup" = 1 ]; then
	check_path stub "$stub"
	check_path stub "$(dirname -- "$checked")"
	stub_dir=$checked
	check_path backup "$(dirname -- "$backup")/${stub_dir##*/}"
	target=$checked
fi
# install.sh records physical paths: a symlink at or above the recorded config
# base (two levels above the stub), or above the backup, appeared later.
if is_linked "$(dirname -- "$(dirname -- "$stub")")" ||
	{ [ "$has_backup" = 1 ] && is_linked "$(dirname -- "$backup")"; }; then
	die "refusing: a parent of the recorded config paths is now a symlink; nothing changed"
fi

created=$(printf '%s' "$created" | awk '!seen[$0]++')

# ---------------------------------------------------------------- overlap

# $1 with the symlinks in its parent dirs resolved; nothing is listed.
physical() {
	up=$(dirname -- "$1")
	while [ ! -d "$up" ] && [ "$up" != / ]; do
		up=$(dirname -- "$up")
	done
	real=$(cd -P -- "$up" 2>/dev/null && pwd -P) || real=$up
	norm "$real/${1#"$up"}"
}

# True if $1 and $2 are equal or one is inside the other.
nested() {
	case $1/ in "$2"/*) return 0 ;; esac
	case $2/ in "$1"/*) return 0 ;; esac
	return 1
}

overlap() {
	nested "$1" "$2" || nested "$(physical "$1")" "$(physical "$2")"
}

backup_real=""
if [ "$has_backup" = 1 ]; then
	! { overlap "$backup" "$target" || overlap "$backup" "$stub_dir"; } ||
		die "refusing: manifest backup and stub dir overlap; nothing changed"
	# A backup that is itself a link to a dir also protects what it points at.
	if [ -L "$backup" ] && [ -d "$backup" ]; then
		backup_real=$(cd -P -- "$backup" 2>/dev/null && pwd -P) || backup_real=""
	fi
fi

while IFS= read -r path; do
	[ -n "$path" ] || continue
	if overlap "$path" "$manifest" || overlap "$path" "$state_dir"; then
		refuse created "overlapping the manifest or state dir"
	fi
	[ "$has_backup" = 1 ] || continue
	if overlap "$path" "$backup" ||
		{ [ -n "$backup_real" ] && nested "$(physical "$path")" "$backup_real"; }; then
		refuse created "overlapping the backup"
	fi
done <<EOF
$created
EOF

# ---------------------------------------------------------------- remove

# True if a dir between the longest trusted root and the last component of
# $1 is a symlink. The roots themselves may be links.
linked_parent() {
	longest=""
	while IFS= read -r base; do
		case $base in '' | /) continue ;; esac
		case $1 in
		"$base"/*) [ "${#base}" -le "${#longest}" ] || longest=$base ;;
		esac
	done <<EOF
$roots
EOF
	cur=$longest
	rest=${1#"$longest"/}
	while :; do
		case $rest in
		*/*) ;;
		*) return 1 ;;
		esac
		cur="$cur/${rest%%/*}"
		rest=${rest#*/}
		[ ! -L "$cur" ] || return 0
	done
}

has_child() {
	while IFS= read -r other; do
		case $other in
		"$1"/*) return 0 ;;
		esac
	done <<EOF
$created
EOF
	return 1
}

# Sets $why and returns 0 if $1 must not be touched.
must_leave() {
	if linked_parent "$1"; then
		why="a parent dir is a symlink"
	elif [ -L "$1" ] && [ -d "$1" ]; then
		why="it is now a symlink to a directory"
	elif { [ -L "$1" ] || { [ -e "$1" ] && [ ! -d "$1" ]; }; } && has_child "$1"; then
		why="a directory created by install was replaced"
	else
		return 1
	fi
}

# False if a missing $1 may only be hidden by an unsearchable parent.
really_gone() {
	up=$(dirname -- "$1")
	while [ ! -e "$up" ] && [ "$up" != / ]; do
		up=$(dirname -- "$up")
	done
	[ ! -d "$up" ] || [ -x "$up" ]
}

# Decide what to leave before the first change.
# A recorded backup that is gone may have been moved back by hand, so the
# restore target dir is kept. A dangling link still counts as present; a backup
# that only cannot be accessed stops the run.
missing=0
if [ "$has_backup" = 1 ] && [ ! -e "$backup" ] && [ ! -L "$backup" ]; then
	really_gone "$backup" ||
		die "cannot access backup $backup; nothing changed, manifest kept"
	# Gone because the config dir moved (D0197 1): refuse, keep the manifest.
	found="$cfg/${backup##*/}"
	old_dir=$(dirname -- "$backup")
	why=""
	if [ -e "$found" ] || [ -L "$found" ]; then
		why="recorded backup $backup is missing, but $found exists; move the config dir back to $old_dir and run again"
	elif [ ! -d "$old_dir" ]; then
		why="recorded backup $backup is missing and its dir is gone (current config dir: $cfg); move the config dir back to $old_dir and run again; if the backup is gone for good, create $old_dir empty, then run again"
	fi
	if [ -n "$why" ]; then
		if [ "$dry" = 1 ]; then
			warn "$why"
			echo "uninstall: [dry-run] a real run would refuse here (exit 1); nothing changed" >&2
			exit 0
		fi
		die "$why; nothing changed, manifest kept"
	fi
	missing=1
	warn "backup $backup is missing; nothing to restore"
fi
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
left=""
while IFS= read -r path; do
	[ -n "$path" ] || continue
	if must_leave "$path"; then
		warn "left $path: $why"
		left="$left$path$nl"
	fi
done <<EOF
$created
EOF

listed() {
	printf '%s\n' "$1" | grep -Fxq -- "$2"
}

# Files first.
failed=0
dirs=""
removed=""
while IFS= read -r path; do
	[ -n "$path" ] || continue
	! listed "$left" "$path" || continue
	if must_leave "$path"; then
		warn "left $path: $why"
		continue
	fi
	case $path in
	*/hyprland.lua)
		if { [ -e "$path" ] || [ -L "$path" ]; } && ! ours "$path"; then
			warn "left $path and its dir: not the hyprqs stub, so it may be your own file"
			continue
		fi
		;;
	*/hyprqs/config.json)
		# Only the one beside the stub dir may be read or removed.
		if { [ -e "$path" ] || [ -L "$path" ]; } &&
			[ "$path" != "$(norm "$(dirname -- "$(dirname -- "$stub")")/hyprqs/config.json")" ]; then
			warn "left $path: not the config.json beside the stub dir"
			continue
		fi
		;;
	esac
	if [ -d "$path" ]; then
		dirs="$dirs$path$nl"
		continue
	fi
	if [ ! -e "$path" ] && [ ! -L "$path" ]; then
		if really_gone "$path"; then
			say "already gone: $path"
		else
			warn "cannot access $path"
			failed=1
		fi
		continue
	fi
	case $path in
	*/hyprqs/config.json)
		if [ -L "$path" ] || [ ! -f "$path" ] ||
			[ "$(cat "$path" 2>/dev/null || echo unreadable)" != "{}" ]; then
			say "kept $path (changed since install)"
			continue
		fi
		;;
	esac
	if [ "$dry" = 1 ]; then
		say "[dry-run] would remove $path"
	elif rm -f -- "$path"; then
		say "removed $path"
	else
		warn "could not remove $path"
		failed=1
		continue
	fi
	removed="$removed$path$nl"
done <<EOF
$created
EOF

# Then directories, deepest first. Only rmdir, so a non-empty one stays.
dirs=$(printf '%s' "$dirs" | awk '{ print length($0) " " $0 }' | sort -rn | sed 's/^[0-9]* //')
while IFS= read -r path; do
	[ -n "$path" ] || continue
	if must_leave "$path"; then
		warn "left $path: $why"
	elif [ "$missing" = 1 ] && [ "$(physical "$path")" = "$(physical "$target")" ]; then
		say "kept dir $path (the backup is missing)"
	elif [ "$dry" = 1 ]; then
		say "[dry-run] would remove dir $path if empty, else leave it"
	elif err=$(LC_ALL=C rmdir -- "$path" 2>&1); then
		say "removed dir $path"
	else
		case $err in
		*"Directory not empty"*) warn "left dir $path (not empty)" ;;
		*)
			warn "could not remove dir $path: $err"
			failed=1
			;;
		esac
	fi
done <<EOF
$dirs
EOF

[ "$failed" = 0 ] ||
	die "some paths could not be removed; manifest and backup kept, fix the cause and run again"

# ---------------------------------------------------------------- restore

json_esc() {
	printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

# Rewrite the manifest with an empty "created" list, so that a run after an
# interrupted restore cannot delete anything that was restored.
# The stub is recorded in the restore target, where the config goes back.
checkpoint() {
	trap '[ -z "$tmp" ] || rm -f -- "$tmp" 2>/dev/null || :' EXIT
	trap 'exit 1' HUP INT TERM
	j_root=$(json_esc "$root") && j_stub=$(norm "$stub") &&
		j_stub=$(json_esc "$target/${j_stub##*/}") &&
		j_backup=$(json_esc "$backup_raw") && j_time=$(json_esc "$time") &&
		tmp=$(mktemp "$state_dir/.install.json.XXXXXX") &&
		printf '{\n  "version": 1,\n  "root": "%s",\n  "stub": "%s",\n  "backup": "%s",\n  "created": [],\n  "time": "%s"\n}\n' \
			"$j_root" "$j_stub" "$j_backup" "$j_time" >"$tmp" &&
		mv -fT -- "$tmp" "$manifest" &&
		tmp=""
}
save_checkpoint() {
	checkpoint ||
		die "could not update $manifest; backup left at $backup, run again"
}
retry="clear or move the directory, then run uninstall again"
# 1 = the manifest stays; maybe = a dry-run cannot tell without listing.
keep=0

if [ "$has_backup" = 1 ]; then
	# An emptied stub dir goes too when the backup is restored elsewhere.
	if [ "$missing" = 0 ] && [ "$stub_dir" != "$target" ] && [ -d "$stub_dir" ] &&
		[ ! -L "$stub_dir" ] && ! must_leave "$stub_dir"; then
		if [ "$dry" = 0 ]; then
			! rmdir -- "$stub_dir" 2>/dev/null || say "removed empty dir $stub_dir"
		elif ! listed "$created" "$stub_dir"; then
			say "[dry-run] would remove dir $stub_dir if empty, else leave it"
		fi
	fi
	# An emptied target dir does not block the restore.
	if [ "$dry" = 0 ] && [ "$missing" = 0 ] && { [ -e "$backup" ] || [ -L "$backup" ]; } &&
		[ -d "$target" ] && [ ! -L "$target" ]; then
		! rmdir -- "$target" 2>/dev/null || say "removed empty dir $target"
	fi
	if [ "$missing" = 1 ]; then
		: # reported above
	elif { [ ! -e "$target" ] && [ ! -L "$target" ]; } ||
		{ [ "$dry" = 1 ] && listed "$removed" "$target"; }; then
		if [ "$dry" = 1 ]; then
			say "[dry-run] would restore $backup to $target"
		else
			save_checkpoint
			if mv -nT -- "$backup" "$target" &&
				[ ! -e "$backup" ] && [ ! -L "$backup" ] &&
				{ [ -e "$target" ] || [ -L "$target" ]; }; then
				say "restored $backup to $target"
			else
				die "could not restore $backup to $target; manifest and backup kept"
			fi
		fi
	elif [ "$dry" = 1 ] && [ -d "$target" ] && [ ! -L "$target" ]; then
		keep=maybe
		say "[dry-run] would restore $backup to $target if that dir ends up empty"
		say "[dry-run] else would keep the backup and the manifest, with \"created\" cleared: $retry"
	else
		keep=1
		if [ "$dry" = 1 ]; then
			say "[dry-run] would clear \"created\" in $manifest"
		else
			save_checkpoint
		fi
		warn "$target still exists; backup left at $backup, manifest kept"
		warn "$retry"
	fi
fi

# ---------------------------------------------------------------- manifest
if [ "$dry" = 1 ]; then
	others=0
	for f in "$state_dir"/* "$state_dir"/.[!.]* "$state_dir"/..?*; do
		[ -e "$f" ] || [ -L "$f" ] || continue
		[ "$f" = "$manifest" ] || others=1
	done
	when=""
	[ "$keep" != maybe ] || when=" after a restore"
	if [ "$keep" = 1 ]; then
		say "[dry-run] would keep $manifest"
	else
		say "[dry-run] would remove $manifest$when"
		if [ "$others" = 0 ] && [ ! -L "$state_dir" ] && [ -r "$state_dir" ] &&
			[ -w "$(dirname -- "$state_dir")" ]; then
			say "[dry-run] would remove dir $state_dir$when"
		else
			say "[dry-run] would keep dir $state_dir"
		fi
	fi
elif [ "$keep" = 0 ]; then
	rm -f -- "$manifest" || die "could not remove $manifest; run again"
	say "removed $manifest"
	if err=$(LC_ALL=C rmdir -- "$state_dir" 2>&1); then
		say "removed dir $state_dir"
	else
		case $err in
		*"Directory not empty"*) say "kept dir $state_dir (not empty)" ;;
		*) warn "could not remove dir $state_dir: $err" ;;
		esac
	fi
fi
warn "restoring or removing the Hyprland config on a running Hyprland triggers autoreload"
if [ "$dry" = 1 ]; then
	say "[dry-run] nothing was changed"
else
	say "done"
fi
exit 0
