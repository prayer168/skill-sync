# daily-sync.ps1 - 每日總控：更新技能，到期時備份到 Google Drive
#   給 Codex 排程「Skill Atlas 每日技能同步」呼叫；網站更新由 Codex 依 ai-skill-atlas 的 AUTO_SYNC.md 接著做。
#
# 用法：
#   powershell -NoProfile -ExecutionPolicy Bypass -File daily-sync.ps1 [-LocalOnly]
#     -LocalOnly   備份不含 GitHub 技能（非主要電腦用）
#
# 結束碼：0 = 全部正常，1 = 有失敗，2 = 完成但有需要你看的事。摘要在 logs/daily-latest.json。
param([switch]$LocalOnly)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch {}
$Utf8 = New-Object System.Text.UTF8Encoding($false)
$LogDir = Join-Path $PSScriptRoot 'logs'
[void][IO.Directory]::CreateDirectory($LogDir)
$PsExe = (Get-Process -Id $PID).Path
$Failed = New-Object System.Collections.Generic.List[string]
$Attention = New-Object System.Collections.Generic.List[string]
$Sum = [ordered]@{ time = (Get-Date -Format 's'); status = ''; updated = @(); backup = ''; failed = @(); attention = @(); notes = @() }

function Read-Latest([string]$name, [datetime]$since) {
    # 只採用這次執行產生的結果，避免把舊結果當成成功
    $p = Join-Path $LogDir $name
    if (-not (Test-Path -LiteralPath $p) -or (Get-Item -LiteralPath $p).LastWriteTime -lt $since) { return $null }
    return ([IO.File]::ReadAllText($p, [Text.Encoding]::UTF8) | ConvertFrom-Json)
}
function Run-Step([string]$file, [string[]]$more) {
    $ErrorActionPreference = 'Continue'
    & $PsExe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot $file) @more | Out-Host
    return $LASTEXITCODE
}

# 先更新 skill-sync 自己，接下來兩步才會用到最新程式
$ErrorActionPreference = 'Continue'
$o = & git -C $PSScriptRoot pull --ff-only -q 2>&1 | ForEach-Object { "$_" }
$pullCode = $LASTEXITCODE
$ErrorActionPreference = 'Stop'
if ($pullCode -ne 0) { $Attention.Add("skill-sync 無法更新自己，沿用本機版本：$(@($o) -join ' ')") }

Write-Host '=== 1. 更新 Codex、Claude Code、Antigravity 技能 ==='
try {
    $t0 = (Get-Date).AddSeconds(-2)
    $code = Run-Step 'sync-skills.ps1' @()
    $r = Read-Latest 'sync-latest.json' $t0
    if (-not $r) { $Failed.Add("技能更新沒有產生結果（結束碼 $code）") }
    else {
        $Sum.updated = [string[]]@($r.updated)
        foreach ($x in @($r.errors)) { if ($x) { $Failed.Add("技能更新：$x") } }
        foreach ($x in @($r.kept)) { if ($x) { $Attention.Add("有本機修改，保留原樣未更新：$x") } }
        if ($code -ne 0 -and @($r.errors).Count -eq 0) { $Failed.Add("技能更新結束碼 $code") }
    }
} catch { $Failed.Add("技能更新：$($_.Exception.Message)") }

Write-Host '=== 2. 到期時備份到 Google Drive ==='
try {
    $t0 = (Get-Date).AddSeconds(-2)
    $opt = @('-IfDue', '-Quiet'); if (-not $LocalOnly) { $opt += '-IncludeGitHub' }
    $code = Run-Step 'backup-skills.ps1' $opt
    $r = Read-Latest 'backup-latest.json' $t0
    if (-not $r) { $Failed.Add("備份沒有產生結果（結束碼 $code）") }
    else {
        $Sum.backup = [string]$r.status
        if ($r.status -eq '未到期') { $Sum.backup = "未到期，上次備份 $($r.lastSuccess)" }
        elseif ($r.backup) { $Sum.backup = "$($r.status)：$($r.backup)（$($r.zipCount) 份 ZIP）" }
        foreach ($x in @($r.issues)) { if ($x) { if ($r.status -eq '失敗') { $Failed.Add("備份：$x") } else { $Attention.Add("備份：$x") } } }
        $Sum.notes = [string[]]@($r.notes | Where-Object { $_ })
        if ($code -eq 1 -and $r.status -ne '失敗') { $Failed.Add('備份異常結束') }
    }
} catch { $Failed.Add("備份：$($_.Exception.Message)") }

$exit = 0; $Sum.status = '正常'
if ($Attention.Count) { $exit = 2; $Sum.status = '完成，有需要注意的事' }
if ($Failed.Count) { $exit = 1; $Sum.status = '有失敗' }
$Sum.failed = [string[]]$Failed.ToArray(); $Sum.attention = [string[]]$Attention.ToArray()
[IO.File]::WriteAllText((Join-Path $LogDir 'daily-latest.json'), ($Sum | ConvertTo-Json -Depth 4), $Utf8)
Write-Host ''
Write-Host "=== 結果：$($Sum.status) ==="
Write-Host "更新 $(@($Sum.updated).Count) 項；備份：$($Sum.backup)"
foreach ($x in $Failed) { Write-Host "[失敗] $x" }
foreach ($x in $Attention) { Write-Host "[注意] $x" }
foreach ($x in $Sum.notes) { Write-Host "[說明] $x" }
exit $exit
