# install-task.ps1 - register (or remove) the "SkillSync" scheduled task for the current user.
#   Runs sync-skills.ps1 daily at 08:00 and at logon. If the PC was off at 08:00,
#   it runs as soon as the PC is available (StartWhenAvailable).
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File install-task.ps1            # install / update
#   powershell -NoProfile -ExecutionPolicy Bypass -File install-task.ps1 -Uninstall # remove

param([switch]$Uninstall, [string]$Time = '08:00')

$taskName = 'SkillSync'

if ($Uninstall) {
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
    Write-Host "Removed task $taskName"
    exit 0
}

$script = Join-Path $PSScriptRoot 'sync-skills.ps1'
$action = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$script`""
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -RunOnlyIfNetworkAvailable `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 30) -MultipleInstances IgnoreNew
$daily = New-ScheduledTaskTrigger -Daily -At $Time
$logon = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
$desc = 'Pull the latest skills listed in skills.json (Claude Code / Agents / Codex).'

try {
    Register-ScheduledTask -TaskName $taskName -Action $action -Trigger @($daily, $logon) `
        -Settings $settings -Description $desc -Force -ErrorAction Stop | Out-Null
    Write-Host "Installed task $taskName (daily $Time + at logon)"
} catch {
    # Logon triggers can need admin rights on some PCs; fall back to the daily trigger only.
    Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $daily `
        -Settings $settings -Description $desc -Force -ErrorAction Stop | Out-Null
    Write-Host "Installed task $taskName (daily $Time; logon trigger needs admin, skipped)"
}
