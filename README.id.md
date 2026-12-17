# ssd-wear-doctor (Bahasa Indonesia)

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE) ![Windows](https://img.shields.io/badge/Windows-no%20admin-0078D6.svg) ![Linux | macOS](https://img.shields.io/badge/Linux%20%7C%20macOS-one--shot%20check-555.svg) ![Agent skill](https://img.shields.io/badge/agent%20skill-SKILL.md-8A63D2.svg)

Cari tahu **apa** yang bikin SSD cepat aus, pakai angka, lalu kurangi. Dibuat untuk laptop developer
yang dipakai tes, agen AI, build, browser, dan VM, yang bisa menulis ratusan GB per hari.

> CrystalDiskInfo bilang health 89% padahal belum setahun. Laptopnya menulis ±600 GB per hari.
> Repo ini alat yang kami bikin untuk mencari penyebabnya, dan apa yang benar-benar membantu.

**Ukur → cari pelaku → perbaiki → buktikan.** Output asli dari laptop di studi kasus:

<p align="center"><img src="assets/terminal.svg" alt="Output asli ssd-check.ps1 dan ssd-report.ps1 di laptop studi kasus" width="100%"></p>

## Isi
- **Skill untuk agen AI** (`skills/ssd-wear-doctor/SKILL.md`): ukur dulu, cari pelaku, perbaiki,
  buktikan dengan angka sebelum/sesudah.
- **Skrip Windows tanpa admin**: `ssd-check.ps1` (cek 70 detik), `install-logger.ps1` + `ssd-log.ps1`
  (pencatat latar, sampel tiap 10 detik, ±100 MB RAM), `ssd-report.ps1` (ringkasan harian dan
  linimasa ledakan per menit).
- **Linux / macOS**: skrip cek sekali jalan. Sudah dicek sintaksnya, **belum dijalankan di mesin
  asli**; tolong laporkan hasilnya.
- **Referensi** (bahasa Inggris): cara penghitung menipu, katalog penyebab dengan label status,
  perbaikan Laravel yang terbukti, dan FAQ (arti health 50% / 0%, beda aus dan bad sector).

## Mulai cepat (Windows)
```powershell
git clone https://github.com/naufaljct48/ssd-wear-doctor
cd ssd-wear-doctor\skills\ssd-wear-doctor\scripts\windows
powershell -NoProfile -ExecutionPolicy Bypass -File .\ssd-check.ps1          # 70 detik
powershell -NoProfile -ExecutionPolicy Bypass -File .\install-logger.ps1     # mulai mencatat
# pakai laptop seperti biasa seharian, besoknya:
powershell -NoProfile -ExecutionPolicy Bypass -File .\ssd-report.ps1 -Minutes
```
Log ada di `%USERPROFILE%\ssd-wear-log`. Copot pencatat: `install-logger.ps1 -Uninstall` (log tetap
disimpan).

## Pakai sebagai skill agen AI
```bash
npx skills add naufaljct48/ssd-wear-doctor          # Claude Code, Codex, OpenCode, Cursor...
npx skills add naufaljct48/ssd-wear-doctor -g       # untuk semua proyek
```
Atau manual: salin folder `skills/ssd-wear-doctor` ke `~/.claude/skills/` (atau `.claude/skills/`
di proyek). Lalu tanya: *"kenapa SSD saya cepat aus?"*. Skill menyuruh agen mengukur dulu sebelum
menyarankan apa pun, dan melaporkan angka sebelum/sesudah.

## Health 50% itu bahaya?
Tidak. Itu perkiraan pabrik soal jatah tulis yang sudah terpakai. Yang perlu diawasi: **Available
Spare** (jangan sampai mendekati threshold), **Media and Data Integrity Errors** (harus 0), dan
**Critical Warning** (harus 0). Backup tetap wajib berapa pun health-nya. Detail di
[faq.md](skills/ssd-wear-doctor/references/faq.md).

## Keamanan
Skrip hanya membaca penghitung dan menulis file log sendiri. Tidak mengubah Windows, database,
browser, atau registry. Saran perbaikan yang mengubah setelan mencantumkan cara membatalkannya.

## Lisensi
MIT
