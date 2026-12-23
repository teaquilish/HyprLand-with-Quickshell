#!/bin/sh
# Memory and CPU of one process: perf.sh <pid> [seconds] (default 60).
# Line 1: key=value for logs. Line 2: human summary in MB.
set -eu

usage() {
	echo "usage: perf.sh <pid> [seconds]" >&2
	exit 1
}

[ "$#" -ge 1 ] && [ "$#" -le 2 ] || usage
pid=$1
secs=${2:-60}
case $pid in '' | *[!0-9]*) usage ;; esac
case $secs in '' | *[!0-9]* | 0) usage ;; esac

if [ ! -r "/proc/$pid/status" ] || [ ! -r "/proc/$pid/stat" ]; then
	echo "perf.sh: no readable /proc/$pid (process missing?)" >&2
	exit 1
fi

# utime + stime in clock ticks. comm (field 2) may hold spaces, so cut
# everything up to the last ')' first; field 14 then becomes field 12.
ticks() {
	_s=$(cat "/proc/$pid/stat" 2>/dev/null) || return 1
	[ -n "$_s" ] || return 1
	printf '%s\n' "$_s" | sed 's/^.*) //' | awk '{ print $12 + $13 }'
}

# $1: key in the status snapshot read once after the interval.
mem() {
	printf '%s\n' "$status" |
		awk -v k="$1:" '$1 == k { print $2; found = 1 } END { if (!found) print 0 }'
}

gone() {
	echo "perf.sh: process $pid exited during measurement" >&2
	exit 1
}

hz=$(getconf CLK_TCK)
a=$(ticks) || { echo "perf.sh: cannot read /proc/$pid/stat" >&2; exit 1; }
sleep "$secs"
b=$(ticks) || gone
status=$(cat "/proc/$pid/status" 2>/dev/null) || gone
[ -n "$status" ] || gone
rss=$(mem VmRSS)
anon=$(mem RssAnon)
hwm=$(mem VmHWM)

cpu=$(awk -v d="$((b - a))" -v hz="$hz" -v n="$secs" 'BEGIN { printf "%.2f", d / hz / n * 100 }')

printf 'rss_kb=%s rss_anon_kb=%s hwm_kb=%s cpu_pct=%s seconds=%s\n' \
	"$rss" "$anon" "$hwm" "$cpu" "$secs"
awk -v r="$rss" -v a="$anon" -v h="$hwm" -v c="$cpu" -v n="$secs" -v p="$pid" 'BEGIN {
	printf "pid %s: RSS %.1f MB, RssAnon %.1f MB, peak %.1f MB, CPU %s %% over %s s\n",
		p, r / 1024, a / 1024, h / 1024, c, n
}'
