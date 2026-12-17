# ssd-wear-doctor — start the logger now and at every logon (no admin: uses the Startup folder).
#   powershell -NoProfile -ExecutionPolicy Bypass -File install-logger.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File install-logger.ps1 -Uninstall
param([switch]$Uninstall)

$script = Join-Path $PSScriptRoot 'ssd-log.ps1'
$startup = [Environment]::GetFolderPath('Startup')
$vbs = Join-Path $startup 'ssd-wear-doctor-logger.vbs'
$logDir = Join-Path $env:USERPROFILE 'ssd-wear-log'

# Only PowerShell processes that run a file named ssd-log.ps1 via -File (not shells that
# merely mention the name in a command).
function Get-Logger {
    Get-CimInstance Win32_Process | Where-Object {
        $_.Name -eq 'powershell.exe' -and $_.CommandLine -match '-File\s+"?[^"]*\\ssd-log\.ps1"?\s*$'
    }
}

if ($Uninstall) {
    Remove-Item $vbs -Force -ErrorAction SilentlyContinue
    Get-Logger | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    "Logger removed. Logs are kept in $logDir."
    return
}

# Build the VBScript line without nested PowerShell quoting (PowerShell 5.1 mangles "" inside $()).
$q = [char]34
$cmd = 'powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File ' + $q + $script + $q
$vbsCmd = $cmd.Replace([string]$q, [string]$q + $q)
# UTF-16 so paths with non-ASCII characters (user names with accents, CJK) survive.
('CreateObject(' + $q + 'WScript.Shell' + $q + ').Run ' + $q + $vbsCmd + $q + ', 0, False') | Set-Content -Encoding Unicode $vbs

# Restart a logger that runs from another folder (repo moved); keep one that runs this copy.
foreach ($p in Get-Logger) {
    if ($p.CommandLine -notlike "*$script*") { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
}
if (-not (Get-Logger)) { Start-Process wscript.exe -ArgumentList ($q + $vbs + $q) }
"Installed: $vbs"
"Log: $logDir\writes-YYYYMMDD.csv"
"Report: powershell -NoProfile -ExecutionPolicy Bypass -File " + $q + (Join-Path $PSScriptRoot 'ssd-report.ps1') + $q
