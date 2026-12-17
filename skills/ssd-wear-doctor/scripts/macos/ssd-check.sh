#!/usr/bin/env bash
# ssd-wear-doctor — one-shot check for macOS (no root for the totals).
#   bash ssd-check.sh [seconds=60]
# Prints: bytes written by all block storage drivers since boot (IORegistry), a live sample,
# swap usage, and the commands for per-process / per-file attribution (need sudo).
# The IORegistry total covers EVERY attached block device (external/USB disks, mounted .dmg
# images), not only the internal SSD. "Since boot" includes sleep. Units: decimal MB/GB.
# Status: syntax-checked, NOT yet run on a real Mac by the authors. Field names in IORegistry can
# differ between Intel and Apple Silicon machines. Report issues.
set -u
export LC_ALL=C
SEC=${1:-60}
case "$SEC" in ''|*[!0-9]*|0) SEC=60 ;; esac

written() {
  ioreg -r -c IOBlockStorageDriver -l 2>/dev/null \
    | grep -o '"Bytes (Write)"=[0-9]*' | awk -F= '{s+=$2} END{printf "%.0f\n", s+0}'
}

boot=$(sysctl -n kern.boottime | sed -E 's/.*sec = ([0-9]+).*/\1/')
case "$boot" in ''|*[!0-9]*) boot="" ;; esac
now=$(date +%s)
w0=$(written)
if [ -n "$boot" ]; then
  hours=$(awk -v n="$now" -v b="$boot" 'BEGIN{h=(n-b)/3600; if (h<0.1) h=0.1; printf "%.2f", h}')
  echo "== Since boot ($hours h, includes sleep)"
else
  hours=""
  echo "== Since boot (boot time unreadable)"
fi
if [ "$w0" != "0" ] && [ -n "$hours" ]; then
  awk -v w="$w0" -v h="$hours" 'BEGIN{gb=w/1e9; printf "   Written: %.1f GB (%.1f GB/h, ~%.0f GB per 24 h)\n", gb, gb/h, gb/h*24}'
elif [ "$w0" = "0" ]; then
  echo "   IORegistry has no 'Bytes (Write)' statistics on this Mac. Use Activity Monitor -> Disk."
fi
sysctl vm.swapusage

if [ "$w0" != "0" ]; then
  echo "== Sampling $SEC s ..."
  sleep "$SEC"
  w1=$(written)
  awk -v a="$w0" -v b="$w1" -v s="$SEC" 'BEGIN{mb=(b-a)/1e6; printf "   Disk wrote %.0f MB (%.1f GB/h)\n", mb, mb/1000*3600/s}'
fi

cat <<'TXT'
== Attribution
   Per process : Activity Monitor -> Disk tab -> sort by Bytes Written
   Per file    : sudo fs_usage -w -f diskio -t 30      (process, path and size of each disk I/O)
   Swap        : vm_stat 1   (watch Pageouts / Swapouts)
   SMART       : smartctl -a disk0   (smartmontools; usually works without sudo on Apple Silicon)
   Note: macOS iostat MB/s is read+write combined; do not quote it as writes.
Healthy developer machine: well under 100 GB/day.
TXT
