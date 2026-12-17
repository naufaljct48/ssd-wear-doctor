# FAQ

## What does "Health 89%" mean?
For NVMe drives, tools show `100 - Percentage Used`. *Percentage Used* is the vendor's estimate of
how much of the rated write endurance is consumed. It is not a failure probability. The NVMe spec
allows it to exceed 100.

## What happens at 50%?
Nothing you will notice. Same speed, same reliability. Half of the rated endurance is used.

## What happens at 0% (Percentage Used = 100%)?
- The rated endurance (TBW) is reached; the warranty usually ends there (warranties are "years OR
  TBW, whichever comes first").
- Most drives keep working, often far beyond. QLC drives have less margin than TLC/MLC.
- Past the rating: more corrected errors, shorter data retention when the drive is unpowered for
  long periods, and some drives switch to **read-only** to protect your data (you can copy files
  out, the OS cannot run normally).

## Is wear the same as bad sectors?
No. Two different things:
- **Wear (Percentage Used / health %)** is a budget meter: how much of the rated write endurance is
  used. It goes up with every GB written, even when every cell is still fine.
- **Bad blocks** ("bad sectors" on hard disks) are cells that actually failed. The SSD controller
  retires them silently and maps in a spare block; you never see a bad sector like on an HDD. You
  see it as **Available Spare** going down and, when a read could not be corrected,
  **Media and Data Integrity Errors** going up.

They are related (worn cells fail more often) but independent in practice: a drive at 50% health
can have zero bad blocks, and a drive at 95% health can already be losing spare blocks. The second
case is the one to act on.

## Which SMART fields actually warn me?
| Field | Healthy | Act when |
|---|---|---|
| Critical Warning | 0 | anything else: back up now |
| Available Spare | 100% | it approaches *Available Spare Threshold* (often 10%): replace |
| Media and Data Integrity Errors | 0 | it starts to rise: back up, plan replacement |
| Percentage Used | any | only for planning: remaining = (TBW - written) / GB per day |

A controller can die suddenly at 100% health. Backups matter more than the percentage.

## How do I compute my rate?
`Data Units Written x 512,000 bytes` = host writes. Divide by `Power On Hours` for GB per powered
hour. Example: 37,354 GB / 1,005 h = 37 GB per powered hour: ~300 GB per 8-hour day, or
600-900 GB if the machine stays on 16-24 hours a day.
For a 150 TBW drive that is a few hundred powered days; at 100 GB/day it is several years.

## Why do my counters disagree?
See [measurement.md](measurement.md): process counters include network/IPC (too high for browsers)
and miss kernel-flushed writes (too low for memory-mapped files, VMs, snapshots).
