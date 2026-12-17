#!/usr/bin/env bash
# ssd-wear-doctor — one-shot check for Linux (no root needed for the device totals).
#   bash ssd-check.sh [seconds=60] [device]
# Prints: writes since boot for each whole disk, a live sample, top writers (needs root to see
# other users' processes), swap-out, and SMART if smartctl and root are available.
# Units: decimal MB/GB (1e6/1e9), like drive TBW ratings. "Since boot" includes suspend time.
# Status: syntax-checked, NOT yet run on real Linux hardware by the authors. Report issues.
set -u
export LC_ALL=C
SEC=${1:-60}
DEV=${2:-}
case "$SEC" in ''|*[!0-9]*|0) SEC=60 ;; esac

# Whole physical disks only: skip zram/ram/loop/floppy/network block devices.
disks() {
  lsblk -dn -o NAME,TYPE 2>/dev/null | awk '$2=="disk" && $1 !~ /^(zram|ram|loop|fd|nbd)/ {print $1}' \
    | while read -r d; do [ -r "/sys/block/$d/stat" ] && echo "$d"; done
}
[ -z "$DEV" ] && DEV=$(disks | head -n1)
[ -z "$DEV" ] && { echo "No disk found (lsblk)"; exit 1; }
[ -r "/sys/block/$DEV/stat" ] || { echo "Cannot read /sys/block/$DEV/stat"; exit 1; }

up=$(awk '{print $1}' /proc/uptime)
echo "== Since boot ($(awk -v u="$up" 'BEGIN{printf "%.1f", u/3600}') h, includes suspend)"
for d in $(disks); do
  w=$(awk '{print $7}' "/sys/block/$d/stat")
  awk -v w="$w" -v u="$up" -v d="$d" 'BEGIN{h=u/3600; if (h<0.1) h=0.1; gb=w*512/1e9; printf "   %s: %.1f GB written (%.1f GB/h, ~%.0f GB per 24 h)\n", d, gb, gb/h, gb/h*24}'
done
so=$(awk '/^pswpout /{print $2}' /proc/vmstat)
so=${so:-0}
pg=$(getconf PAGESIZE)
awk -v s="$so" -v p="$pg" 'BEGIN{printf "   Swapped out since boot: %.1f GB\n", s*p/1e9}'

echo "== Sampling $SEC s on $DEV ..."
declare -A before
for f in /proc/[0-9]*/io; do
  pid=${f#/proc/}; pid=${pid%/io}
  v=$(awk '/^write_bytes/{print $2}' "$f" 2>/dev/null)
  [ -n "$v" ] && before[$pid]=$v
done
a=$(awk '{print $7}' "/sys/block/$DEV/stat"); so0=$so
sleep "$SEC"
b=$(awk '{print $7}' "/sys/block/$DEV/stat"); so1=$(awk '/^pswpout /{print $2}' /proc/vmstat)
so1=${so1:-0}
awk -v a="$a" -v b="$b" -v s="$SEC" 'BEGIN{mb=(b-a)*512/1e6; printf "   Disk wrote %.0f MB (%.1f GB/h)\n", mb, mb/1000*3600/s}'
awk -v a="$so0" -v b="$so1" -v p="$pg" 'BEGIN{printf "   Swapped out %.0f MB\n", (b-a)*p/1e6}'

echo "   Top writers (write_bytes = charged when pages are dirtied, includes shared mmap):"
for f in /proc/[0-9]*/io; do
  pid=${f#/proc/}; pid=${pid%/io}
  v=$(awk '/^write_bytes/{print $2}' "$f" 2>/dev/null)
  [ -n "$v" ] || continue
  base=${before[$pid]:-0}
  delta=$(( v - base ))
  [ "$delta" -gt 1000000 ] && printf "%10.1f MB  %6s  %s\n" "$(awk -v d="$delta" 'BEGIN{print d/1e6}')" "$pid" "$(tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null | cut -c1-90)"
done | sort -rn | head -10
[ "$(id -u)" -ne 0 ] && echo "   (not root: other users' processes are hidden)"

echo "== SMART"
if command -v smartctl >/dev/null && [ "$(id -u)" -eq 0 ]; then
  smartctl -A "/dev/$DEV" | grep -Ei 'Percentage Used|Data Units Written|Power On Hours|Available Spare|Media and Data|Critical Warning|Total_LBAs_Written|Wear_Leveling'
else
  echo "   run as root with smartmontools: sudo smartctl -A /dev/$DEV   (or: sudo nvme smart-log /dev/$DEV)"
fi
echo "Healthy developer machine: well under 100 GB/day. Live per-process view: sudo iotop -aoP"
