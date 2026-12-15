# backup-skills.ps1 - 把技能備份到 Google Drive 資料夾
#   內容：Codex、Claude Code、.agents、Antigravity 的本機技能；加 -IncludeGitHub 時再備份帳號內全部 GitHub 技能。
#   只讀取技能並新增備份資料夾，不更新、不刪除任何技能或舊備份。
#
# 用法：
#   powershell -NoProfile -ExecutionPolicy Bypass -File backup-skills.ps1 [-IncludeGitHub] [-IfDue] [-Quiet] [-BackupRoot 路徑]
#     -IfDue   到期才備份：週日，或距上次備份滿 7 天；上次不完整則滿 3 天就重試
#     -Quiet   有問題時不跳出視窗（由呼叫端回報）
param([switch]$IncludeGitHub, [switch]$IfDue, [switch]$Quiet, [string]$BackupRoot = '')

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch {}
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$WaitStep = 30; $DriveTries = 60; $SyncTries = 80
if ($env:BB_TEST) { $WaitStep = 0; $DriveTries = 2; $SyncTries = 2 }
$Roots = @(
    @{ Kind = 'local';       Label = 'Codex';             Path = (Join-Path $HOME '.codex/skills') },
    @{ Kind = 'claude';      Label = 'Claude Code';       Path = (Join-Path $HOME '.claude/skills') },
    @{ Kind = 'agents';      Label = '共用 .agents';      Path = (Join-Path $HOME '.agents/skills') },
    @{ Kind = 'antigravity'; Label = 'Antigravity';       Path = (Join-Path $HOME '.gemini/config/skills') }
)
$SkipDirs = @('.git', '__pycache__', 'node_modules', '.venv', 'venv')
$SecretPattern = '^(\.env(\..+)?|credentials.*\.json|token.*\.json|client_secret.*|id_rsa|.*\.pem|.*\.pfx)$'

$Stamp = Get-Date -Format 'yyyy-MM-dd-HHmmss'
$Issues = New-Object System.Collections.Generic.List[string]
$Notes = New-Object System.Collections.Generic.List[string]
$Utf8 = New-Object System.Text.UTF8Encoding($false)
$LogDir = Join-Path $PSScriptRoot 'logs'
[void][IO.Directory]::CreateDirectory($LogDir)
$LogFile = Join-Path $LogDir "backup-$Stamp.log"
$PsExe = (Get-Process -Id $PID).Path
$Result = [ordered]@{ stamp = $Stamp; computer = $env:COMPUTERNAME; status = '進行中'; step = '開始' }

function Say([string]$m, [string]$c = 'Gray') {
    Write-Host $m -ForegroundColor $c
    [IO.File]::AppendAllText($script:LogFile, ("{0} {1}`r`n" -f (Get-Date -Format 'HH:mm:ss'), $m), $script:Utf8)
}
function Issue([string]$m) { $script:Issues.Add($m); Say "  [注意] $m" 'Yellow' }
function Note([string]$m) { $script:Notes.Add($m); Say "  $m" }
function Sha-Stream($s) {
    $h = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($h.ComputeHash($s)) -replace '-', '').ToLowerInvariant() } finally { $h.Dispose() }
}
function Sha-File([string]$p) {
    $s = New-Object IO.FileStream($p, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try { return (Sha-Stream $s) } finally { $s.Dispose() }
}
function Get-SkillDirs([string]$root) {
    if (-not (Test-Path -LiteralPath $root)) { return @() }
    return @(Get-ChildItem -LiteralPath $root -Directory -Force | Where-Object { $_.Name -ne '.system' -and $_.Name -ne '.git' } | Sort-Object Name)
}
function Get-PackFiles([string]$dir, [string]$prefix, $files, $left) {
    foreach ($i in Get-ChildItem -LiteralPath $dir -Force) {
        $rel = $prefix + $i.Name
        if ($i.PSIsContainer) {
            if ($SkipDirs -contains $i.Name) { if ($i.Name -ne '.git' -and $i.Name -ne '__pycache__') { $left.Add($rel + '/') }; continue }
            if ($i.Attributes -band [IO.FileAttributes]::ReparsePoint) { $left.Add($rel + '/ (連結)'); continue }
            Get-PackFiles $i.FullName ($rel + '/') $files $left
        } elseif ($i.Name -match $SecretPattern) { $left.Add($rel + ' (憑證)') }
        elseif ($i.Name -ne '.git') { $files.Add(@($rel, $i.FullName)) }
    }
}
function New-VerifiedZip([string]$src, [string]$dest) {
    $files = New-Object System.Collections.Generic.List[object]
    $left = New-Object System.Collections.Generic.List[string]
    Get-PackFiles $src '' $files $left
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('bbskill-' + [Guid]::NewGuid().ToString('N') + '.zip')
    $pending = "$dest.partial"
    try {
        $want = @{}
        $z = [IO.Compression.ZipFile]::Open($tmp, [IO.Compression.ZipArchiveMode]::Create)
        try {
            foreach ($f in $files) {
                $want[$f[0]] = Sha-File $f[1]
                [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($z, $f[1], $f[0], [IO.Compression.CompressionLevel]::Optimal)
            }
        } finally { $z.Dispose() }
        $z = [IO.Compression.ZipFile]::OpenRead($tmp)
        try {
            if ($z.Entries.Count -ne $files.Count) { throw "ZIP 檔案數不符：$src" }
            foreach ($e in $z.Entries) {
                $s = $e.Open()
                try { if ((Sha-Stream $s) -ne $want[$e.FullName]) { throw "ZIP 內容不符：$($e.FullName)" } } finally { $s.Dispose() }
            }
        } finally { $z.Dispose() }
        $sha = Sha-File $tmp
        [void][IO.Directory]::CreateDirectory((Split-Path $dest -Parent))
        for ($n = 1; $n -le 3; $n++) {
            try {
                [IO.File]::Copy($tmp, $pending, $true)
                if ((Sha-File $pending) -ne $sha) { throw "備份檔案核對不符：$dest" }
                [IO.File]::Move($pending, $dest)
                break
            } catch { if ($n -eq 3) { throw }; Start-Sleep -Seconds (2 * $n) }
        }
        return [pscustomobject]@{ sha256 = $sha; files = $files.Count; leftOut = [string[]]$left.ToArray() }
    } finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force }
    }
}
function Backup-Roots([string]$out, [string[]]$kinds) {
    $man = [ordered]@{}
    foreach ($r in $Roots) {
        if ($kinds -notcontains $r.Kind) { continue }
        $dirs = Get-SkillDirs $r.Path
        Say ("  {0}：{1} 個資料夾" -f $r.Label, $dirs.Count)
        foreach ($d in $dirs) {
            $rel = '{0}/{0}-{1}.zip' -f $d.Name, $r.Kind
            $v = New-VerifiedZip $d.FullName (Join-Path $out $rel)
            $man[$rel] = $v
            if ($v.leftOut.Count) { Note ("{0}/{1} 未放進 ZIP：{2}" -f $r.Label, $d.Name, ($v.leftOut -join '、')) }
        }
    }
    return $man
}
function Write-Report([string]$out, $man, [string]$title, [string]$file, [string[]]$extra) {
    $l = New-Object System.Collections.Generic.List[string]
    $l.Add("# $title"); $l.Add('')
    $l.Add("- 報告資料夾：$out"); $l.Add("- 報告檔名：$file"); $l.Add("- 電腦：$env:COMPUTERNAME")
    $l.Add("- 完成時間：$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz')"); $l.Add("- 已核對 ZIP：$($man.Count) 份（SHA-256 見 manifest）")
    $l.Add('- 雲端狀態：此報告只記錄本機寫入結果')
    foreach ($r in $Roots) {
        $k = @($man.Keys | Where-Object { $_ -like "*-$($r.Kind).zip" })
        $l.Add(''); $l.Add("## $($r.Label)（$($k.Count)）")
        if ($k.Count) { foreach ($x in $k) { $l.Add("- $x") } } else { $l.Add('- 無') }
    }
    foreach ($x in $extra) { $l.Add($x) }
    [IO.File]::WriteAllText((Join-Path $out $file), ($l -join "`r`n"), $Utf8)
}
function New-OutDir {
    $n = 1; $p = Join-Path $BackupRoot (Get-Date -Format 'yyyy-MM-dd-HHmmss')
    $base = $p
    while (Test-Path -LiteralPath $p) { $n++; $p = "$base-$n" }
    [void][IO.Directory]::CreateDirectory($p)
    return $p
}


# 執行同步技能的 BackupAll，回傳新資料夾、結束碼與報告內的問題
function Invoke-BackupAll([string]$tool, [string[]]$more, [string]$tag) {
    $had = @{}; Get-ChildItem -LiteralPath $BackupRoot -Directory | ForEach-Object { $had[$_.Name] = $true }
    $raw = Join-Path $LogDir "backup-$Stamp-$tag.txt"
    $ErrorActionPreference = 'Continue'
    & $PsExe -NoProfile -ExecutionPolicy Bypass -File $tool -Mode BackupAll -BackupRoots $BackupRoot @more *> $raw
    $exit = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'
    $new = @(Get-ChildItem -LiteralPath $BackupRoot -Directory | Where-Object { -not $had.ContainsKey($_.Name) -and (Get-ChildItem -LiteralPath $_.FullName -Filter 'skill-backup-report_*.md') } | Sort-Object Name)
    $dir = $null; $errs = New-Object System.Collections.Generic.List[string]
    # 用工具輸出的資料夾名稱比對，避免誤用其他電腦同時同步進來的備份
    $txt = ''; if (Test-Path -LiteralPath $raw) { $txt = [string](Get-Content -LiteralPath $raw -Raw) }
    $mine = @($new | Where-Object { $txt -match ('[\\/]' + [regex]::Escape($_.Name) + '"') })
    if ($mine.Count) {
        $dir = $mine[-1].FullName
        $rep = @(Get-ChildItem -LiteralPath $dir -Filter 'skill-backup-report_*.md')[0].FullName
        $on = $false
        foreach ($line in [IO.File]::ReadAllLines($rep, [Text.Encoding]::UTF8)) {
            if ($line -match '^## Issues') { $on = $true; continue }
            if ($on -and $line -match '^## ') { $on = $false }
            if ($on -and $line -match '^- (.+)$') { $errs.Add($Matches[1]) }
        }
    }
    $real = @($errs | Where-Object { $_ -notmatch 'contains Git submodules' })
    if ($exit -ne 0 -and $errs.Count -eq 0) { $real = @("詳見 $raw") }
    $sub = @($errs | Where-Object { $_ -match 'contains Git submodules' })
    # 結束碼非 0，但只是 submodule 提醒時，仍算完成
    $ok = [bool]($dir -and ($exit -eq 0 -or ($sub.Count -gt 0 -and $real.Count -eq 0)))
    return [pscustomobject]@{ Dir = $dir; Exit = $exit; Ok = $ok; Real = $real; Sub = $sub }
}

# 各台電腦的雲端硬碟代號和路徑可能不同，自動尋找既有的備份資料夾
function Find-BackupRoot {
    $tail = '000000000backup\0000000000數位教材\skill'
    $bases = @()
    foreach ($d in [IO.DriveInfo]::GetDrives()) { if ($d.IsReady) { $bases += (Join-Path $d.Name '我的雲端硬碟') } }
    $bases += (Join-Path $HOME '我的雲端硬碟')
    foreach ($b in $bases) { foreach ($x in @($b, (Join-Path $b 'google drive'))) { $c = Join-Path $x $tail; if (Test-Path -LiteralPath $c) { return $c } } }
    return ''
}
function Save-Latest { [IO.File]::WriteAllText((Join-Path $LogDir 'backup-latest.json'), ($Result | ConvertTo-Json -Depth 5), $Utf8) }

# 上次備份的時間；只含本機的備份不算完整備份
$StateFile = Join-Path $LogDir 'backup-last-success.json'
if ($IfDue) {
    $last = $null; $days = 7
    if (Test-Path -LiteralPath $StateFile) {
        try {
            $s = [IO.File]::ReadAllText($StateFile, [Text.Encoding]::UTF8) | ConvertFrom-Json
            if (-not $IncludeGitHub -or $s.includeGitHub) { $last = [datetime]::ParseExact([string]$s.date, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture); if (-not $s.complete) { $days = 3 } }
        } catch { $last = $null }
    }
    $today = (Get-Date).Date
    if ($env:BB_TEST_TODAY) { $today = [datetime]::ParseExact($env:BB_TEST_TODAY, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) }
    $due = (-not $last) -or (($today - $last).Days -ge $days) -or ($today.DayOfWeek -eq 'Sunday' -and $last -lt $today)
    if (-not $due) {
        $Result.status = '未到期'; $Result.step = '略過'; $Result.lastSuccess = $last.ToString('yyyy-MM-dd'); $Result.issues = [string[]]@()
        Say "上次備份：$($last.ToString('yyyy-MM-dd'))，今天不用備份。"
        Save-Latest
        exit 0
    }
}

try {
    Say '=== 技能備份 ===' 'Cyan'
    $Result.step = '等待 SkillSync'
    if (Get-Command Get-ScheduledTask -ErrorAction SilentlyContinue) {
        Start-Sleep -Seconds $WaitStep
        for ($n = 1; $n -le $SyncTries; $n++) {
            $t = Get-ScheduledTask -TaskName 'SkillSync' -ErrorAction SilentlyContinue
            if (-not $t -or "$($t.State)" -ne 'Running') { break }
            if ($n -eq 1) { Say '  SkillSync 正在更新，等它完成…' }
            if ($n -eq $SyncTries) { Issue 'SkillSync 超過 40 分鐘仍在執行，直接開始備份' }
            Start-Sleep -Seconds $WaitStep
        }
    }
    $Result.step = '等待雲端硬碟'
    for ($n = 1; ; $n++) {
        if (-not $BackupRoot) { $BackupRoot = Find-BackupRoot }
        if ($BackupRoot -and (Test-Path -LiteralPath $BackupRoot)) { break }
        if ($n -ge $DriveTries) { throw '找不到雲端硬碟裡的備份資料夾。請確認 Google Drive 已開啟並登入。' }
        if ($n -eq 1) { Say '  等待 Google Drive 啟動…' }
        Start-Sleep -Seconds $WaitStep
    }
    $Result.backupRoot = $BackupRoot

    if ($IncludeGitHub) { Say '[1/2] Codex 技能與全部 GitHub 技能（完整掃描，需要較久）…' 'Cyan' } else { Say '[1/2] 這台電腦不重複備份 GitHub 技能' 'Cyan' }
    $Result.step = 'Codex 與 GitHub 備份'
    $tool = Join-Path $HOME '.codex/skills/skill-sync-backup/scripts/Sync-CodexSkill.ps1'
    $out = $null; $Result.githubScan = '無'
    if (-not $IncludeGitHub) { $Result.githubScan = '不含（由主要電腦備份）' }
    elseif ((Test-Path -LiteralPath $tool) -and (Get-Command gh -ErrorAction SilentlyContinue)) {
        $b = Invoke-BackupAll $tool @('-ScanAllGitHubRepos', '-MaxGitHubRepos', '1000') 'full'
        if ($b.Dir) { $out = $b.Dir }
        if ($b.Ok) { $Result.githubScan = '完整' }
        else {
            Issue ("GitHub 完整掃描中斷（結束碼 $($b.Exit)）：" + ($b.Real -join '；'))
            $c = Invoke-BackupAll $tool @('-MaxGitHubRepos', '1000') 'quick'
            if ($c.Dir) { $out = $c.Dir }
            if ($c.Ok) { $Result.githubScan = '快速'; Issue '已改用快速搜尋補備份，可能少了名稱不含關鍵字的 GitHub 技能' }
            else { Issue ('快速搜尋也沒有完成：' + ($c.Real -join '；')) }
            $b = $c
        }
        foreach ($s in $b.Sub) { Note "未備份（含 submodule）：$s" }
    } else { Issue '找不到 gh 或同步技能，這次沒有 GitHub 備份' }

    Say '[2/2] 本機技能…' 'Cyan'
    $Result.step = '本機技能備份'
    $kinds = @('claude', 'agents', 'antigravity')
    if (-not $out) { $out = New-OutDir; $kinds = @('local') + $kinds }
    $man = Backup-Roots $out $kinds

    $Result.step = '核對清單'
    $all = [ordered]@{}
    Get-ChildItem -LiteralPath $out -Recurse -Filter '*.zip' | Sort-Object FullName | ForEach-Object {
        $all[$_.FullName.Substring($out.Length + 1).Replace('\', '/')] = Sha-File $_.FullName
    }
    foreach ($p in Get-ChildItem -LiteralPath $out -Recurse -Filter '*.partial') { Issue "有未完成的檔案：$($p.Name)" }
    [IO.File]::WriteAllText((Join-Path $out 'manifest.json'), (@{ mode = '技能備份'; archives = $all } | ConvertTo-Json -Depth 6), $Utf8)
    $gh = @($all.Keys | Where-Object { $_ -like '*-github.zip' }).Count
    $ex = @('', '## GitHub 技能', "- ZIP：$gh 份，掃描方式：$($Result.githubScan)", '- Codex 與 GitHub 的清單見同資料夾的 skill-backup-report_*.md', '', '## 問題')
    if ($Issues.Count + $Notes.Count) { foreach ($x in $Issues) { $ex += "- $x" }; foreach ($x in $Notes) { $ex += "- $x" } } else { $ex += '- 無' }
    Write-Report $out $man '技能備份報告：技能備份（跨平台）' "cross-platform-report_$(Split-Path $out -Leaf).md" $ex
    $Result.backup = $out; $Result.zipCount = $all.Count; $Result.githubZipCount = $gh
    $Result.step = '全部步驟'
    if ($Issues.Count) { $Result.status = '完成，有注意事項' } else { $Result.status = '完成' }
    Say "  共 $($all.Count) 份 ZIP（GitHub $gh 份）：$out" 'Green'
} catch {
    $Result.status = '失敗'
    $Issues.Add("在「$($Result.step)」失敗：$($_.Exception.Message)")
    Say "[失敗] $($Result.step)：$($_.Exception.Message)" 'Red'
}
$Result.issues = [string[]]$Issues.ToArray(); $Result.notes = [string[]]$Notes.ToArray()
[IO.File]::WriteAllText((Join-Path $LogDir "backup-$Stamp.json"), ($Result | ConvertTo-Json -Depth 5), $Utf8)
Say "=== $($Result.status) ===" 'Cyan'
if ($Issues.Count -and -not $Quiet) {
    # 有問題才跳出提醒，一小時後自動關閉
    try { [void](New-Object -ComObject WScript.Shell).Popup(("每週技能備份：{0}`n`n{1}`n`n記錄檔：{2}" -f $Result.status, ($Issues -join "`n"), $LogFile), 3600, '技能備份提醒', 48) } catch {}
}
Save-Latest
if ($Result.status -ne '失敗') {
    $d = Get-Date -Format 'yyyy-MM-dd'; if ($env:BB_TEST_TODAY) { $d = $env:BB_TEST_TODAY }
    [IO.File]::WriteAllText($StateFile, ([ordered]@{ date = $d; complete = ($Issues.Count -eq 0); includeGitHub = [bool]$IncludeGitHub; backup = $Result.backup; zipCount = $Result.zipCount } | ConvertTo-Json), $Utf8)
}
if ($Result.status -eq '失敗') { exit 1 }
if ($Issues.Count) { exit 2 }
exit 0
