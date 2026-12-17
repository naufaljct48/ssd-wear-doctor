# ssd-wear-doctor

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE) ![Windows](https://img.shields.io/badge/Windows-no%20admin-0078D6.svg) ![Linux | macOS](https://img.shields.io/badge/Linux%20%7C%20macOS-one--shot%20check-555.svg) ![Agent skill](https://img.shields.io/badge/agent%20skill-SKILL.md-8A63D2.svg)

Find **what** is wearing out your SSD, with numbers, and cut it. Built for developer machines
where test suites, AI coding agents, builds, browsers and VMs write hundreds of GB a day.

> CrystalDiskInfo said 89% health after less than a year. The laptop was writing ~600 GB/day.
> This repo is what we built to find out why, and what actually helped.

**Measure → Attribute → Fix → Prove.** Real output from the laptop in the case study:

<p align="center"><img src="assets/terminal.svg" alt="Real output of ssd-check.ps1 and ssd-report.ps1 on the laptop from the case study" width="100%"></p>

## What you get
- **An agent skill** (`skills/ssd-wear-doctor/SKILL.md`) for Claude Code and other agents that read
  `SKILL.md` skills: measure first, attribute, fix, prove with before/after numbers.
- **Windows scripts, no admin needed**
  - `ssd-check.ps1`: 70-second check: writes since boot, per volume, live rate vs what processes
    admit, RAM/pagefile pressure, verdict.
  - `ssd-log.ps1` + `install-logger.ps1`: background logger (10 s samples, ~2% of one core, ~100 MB
    RAM). Logs physical disk, each volume, NTFS writes per volume (flushed / app-cached / app-direct),
    page-out, every writing process, and the top CPU users during write bursts.
  - `ssd-report.ps1`: daily summary, per-minute burst timeline, hints when writes are not charged
    to any process.
- **Linux / macOS** one-shot checks (`scripts/linux`, `scripts/macos`), syntax-checked, **not yet
  run on real hardware by us**: please report results.
- **References**: how the counters lie ([measurement.md](skills/ssd-wear-doctor/references/measurement.md)),
  a catalog of causes with *sample / cause / impact / fix / verify* and an honest status label
  ([causes.md](skills/ssd-wear-doctor/references/causes.md)), a verified Laravel fix
  ([laravel-tests.md](skills/ssd-wear-doctor/references/laravel-tests.md)), and an
  [FAQ](skills/ssd-wear-doctor/references/faq.md) (what 50% / 0% health means).

## Quick start (Windows)
```powershell
git clone https://github.com/naufaljct48/ssd-wear-doctor
cd ssd-wear-doctor\skills\ssd-wear-doctor\scripts\windows
powershell -NoProfile -ExecutionPolicy Bypass -File .\ssd-check.ps1          # 70 s
powershell -NoProfile -ExecutionPolicy Bypass -File .\install-logger.ps1     # start logging
# work normally for a day, then:
powershell -NoProfile -ExecutionPolicy Bypass -File .\ssd-report.ps1 -Minutes
```
Uninstall: `install-logger.ps1 -Uninstall` (logs stay in `%USERPROFILE%\ssd-wear-log`).

## Use it as an agent skill
```bash
npx skills add naufaljct48/ssd-wear-doctor          # Claude Code, Codex, OpenCode, Cursor...
npx skills add naufaljct48/ssd-wear-doctor -g       # for all your projects
```
Or by hand: copy `skills/ssd-wear-doctor` to `~/.claude/skills/` (or your project's
`.claude/skills/`). Then ask: *"why is my SSD wearing out so fast?"*. The skill tells the agent to
measure before suggesting anything and to report before/after numbers.

## What we found on one machine (details in [case-studies](case-studies/))
| Writer | Evidence | Status |
|---|---|---|
| Test runs replaying 700 migrations each time | 1,050 MB -> 167 MB and 68 s -> 7 s per run | VERIFIED fix |
| MySQL redo log too small (100 MB) | redo 38% + doublewrite 22% of MySQL writes | changed, after not measured yet |
| Game launcher downloading/unpacking on every start | 7.7 GB in 10 minutes | MEASURED |
| Pagefile with 16 GB RAM and many agents | up to 42 GB/day page-out | MEASURED |
| Bursts of ~4 GB/min charged to no process | volume counters vs process counters | OPEN: being traced |

The case study keeps the open questions open on purpose. A wear guide that guesses is worse than
none.

## Safety
The scripts only read counters and write their own log files. Nothing here changes Windows,
databases, browsers or the registry. Fixes in the references are suggestions; the ones that change
a setting list how to undo them ([causes.md -> Undo](skills/ssd-wear-doctor/references/causes.md#undo)).

## License
MIT
