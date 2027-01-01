# sync-skills.ps1 - pull the latest version of each skill listed in skills.json
#
#   git copy      -> git pull --ff-only (a copy with local changes is kept as is and reported)
#   missing       -> git clone
#   not a git dir -> move to <agent>/skill_backups/ then git clone
#   "copies"      -> if content differs, back up the old folder, then copy
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File sync-skills.ps1 [-DryRun] [-Config path]

param(
    [string]$Config = (Join-Path $PSScriptRoot 'skills.json'),
    [switch]$DryRun
)

$ErrorActionPreference = 'Continue'
$script:Errors = 0
$script:ErrorList = New-Object System.Collections.Generic.List[string]
$script:Kept = New-Object System.Collections.Generic.List[string]
$script:Updated = New-Object System.Collections.Generic.List[string]
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

$logDir = Join-Path $PSScriptRoot 'logs'
New-Item -ItemType Directory -Force $logDir | Out-Null
$logFile = Join-Path $logDir ("sync-{0}.log" -f (Get-Date -Format 'yyyyMMdd'))

function Write-Log([string]$level, [string]$msg) {
    $line = "{0} [{1}] {2}" -f (Get-Date -Format 'HH:mm:ss'), $level, $msg
    Write-Host $line
    Add-Content -Path $logFile -Value $line -Encoding UTF8
    if ($level -eq 'ERROR') { $script:Errors++; $script:ErrorList.Add($msg) }
}

function Resolve-HomePath([string]$p) {
    if ($p -match '^~[\\/]') { return (Join-Path $HOME $p.Substring(2)) }
    return $p
}

function Invoke-Git([string[]]$gitArgs) {
    $out = & git @gitArgs 2>&1 | ForEach-Object { "$_" }
    return [pscustomobject]@{ Code = $LASTEXITCODE; Output = ($out -join "`n").Trim() }
}

# <agent>/skills/<name>  ->  <agent>/skill_backups/<name>-<stamp>
function Move-ToBackup([string]$path) {
    $agentRoot = Split-Path (Split-Path $path -Parent) -Parent
    $backupDir = Join-Path $agentRoot 'skill_backups'
    $leaf = Split-Path $path -Leaf
    $verFile = Join-Path $path 'VERSION'
    $ver = ''
    if (Test-Path $verFile) { $ver = '-' + (Get-Content $verFile -TotalCount 1).Trim() }
    $dest = Join-Path $backupDir ("{0}{1}-{2}" -f $leaf, $ver, $stamp)
    if ($DryRun) { Write-Log 'DRY' "would back up $path -> $dest"; return $true }
    New-Item -ItemType Directory -Force $backupDir | Out-Null
    try {
        Move-Item -LiteralPath $path -Destination $dest -ErrorAction Stop
        Write-Log 'INFO' "backed up $path -> $dest"
        return $true
    } catch {
        Write-Log 'ERROR' "backup failed for ${path}: $($_.Exception.Message)"
        return $false
    }
}

function Get-DirHash([string]$dir) {
    $root = (Resolve-Path $dir).Path
    $lines = Get-ChildItem -LiteralPath $root -Recurse -File -Force |
        Where-Object { $_.FullName -notmatch '[\\/](\.git|__pycache__)[\\/]' } |
        ForEach-Object {
            $rel = $_.FullName.Substring($root.Length).Replace('\', '/')
            # Round-trip bytes 1:1 so only CRLF changes in known text files.
            if ($_.Extension -in '.py','.md','.json','.yaml','.yml','.js','.txt' -or $_.Name -eq 'VERSION') {
                $codec = [Text.Encoding]::GetEncoding(28591)
                $raw = [IO.File]::ReadAllBytes($_.FullName)
                $text = $codec.GetString($raw).Replace("`r`n","`n")
                $stream = [IO.MemoryStream]::new($codec.GetBytes($text))
                try { $digest = (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash }
                finally { $stream.Dispose() }
            } else {
                $digest = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash
            }
            "{0} {1}" -f $rel, $digest
        } | Sort-Object
    $bytes = [Text.Encoding]::UTF8.GetBytes(($lines -join "`n"))
    $sha = [Security.Cryptography.SHA256]::Create()
    return [BitConverter]::ToString($sha.ComputeHash($bytes))
}

function Sync-Clone([string]$repo, [string]$target) {
    if ($DryRun) { Write-Log 'DRY' "would clone $repo -> $target"; return }
    New-Item -ItemType Directory -Force (Split-Path $target -Parent) | Out-Null
    $r = Invoke-Git @('clone', '-q', $repo, $target)
    if ($r.Code -ne 0) { Write-Log 'ERROR' "clone failed ($target): $($r.Output)" }
    else { Write-Log 'INFO' "cloned $target"; $script:Updated.Add("$target (new)") }
}

function Sync-Target([string]$repo, [string]$target) {
    if (Test-Path (Join-Path $target '.git')) {
        $remote = (Invoke-Git @('-C', $target, 'remote', 'get-url', 'origin')).Output
        $repoKey = ($repo -replace '\.git$', '').TrimEnd('/')
        if (($remote -replace '\.git$', '').TrimEnd('/') -ne $repoKey) {
            Write-Log 'ERROR' "$target points to '$remote', expected '$repo'; skipped"
            return
        }
        $st = Invoke-Git @('-C', $target, 'status', '--porcelain')
        if ($st.Code -ne 0) { Write-Log 'ERROR' "git status failed (${target}): $($st.Output)"; return }
        if ($st.Output) {
            Write-Log 'WARN' "local changes found, kept as is and not updated: $target"
            $script:Kept.Add($target)
            return
        }
        if ($DryRun) { Write-Log 'DRY' "would git pull --ff-only in $target"; return }
        $before = (Invoke-Git @('-C', $target, 'rev-parse', '--short', 'HEAD')).Output
        $p = Invoke-Git @('-C', $target, 'pull', '--ff-only', '-q')
        if ($p.Code -ne 0) { Write-Log 'ERROR' "pull failed ($target): $($p.Output)"; return }
        $after = (Invoke-Git @('-C', $target, 'rev-parse', '--short', 'HEAD')).Output
        if ($before -eq $after) { Write-Log 'INFO' "up to date $target ($after)" }
        else { Write-Log 'INFO' "updated $target $before -> $after"; $script:Updated.Add("$target $before -> $after") }
    }
    elseif (Test-Path $target) {
        Write-Log 'WARN' "$target exists but is not a git copy; replacing with a fresh clone"
        if (Move-ToBackup $target) { Sync-Clone $repo $target }
    }
    else {
        Sync-Clone $repo $target
    }
}

function Sync-Copy([string]$from, [string]$to) {
    if (-not (Test-Path $from)) { Write-Log 'ERROR' "copy source missing: $from"; return }
    if (Test-Path $to) {
        if ((Get-DirHash $from) -eq (Get-DirHash $to)) { Write-Log 'INFO' "copy up to date $to"; return }
        if (-not (Move-ToBackup $to)) { return }
    }
    if ($DryRun) { Write-Log 'DRY' "would copy $from -> $to"; return }
    New-Item -ItemType Directory -Force (Split-Path $to -Parent) | Out-Null
    try {
        Copy-Item -LiteralPath $from -Destination $to -Recurse -ErrorAction Stop
        Write-Log 'INFO' "copied $from -> $to"
    } catch {
        Write-Log 'ERROR' "copy failed ($to): $($_.Exception.Message)"
    }
}

# Export once per package. Never copy local worktree data into published mirrors.
function Sync-PublishedCopies($skill) {
    $sub = [string]$skill.publishedSubdir
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('skill-sync-' + [guid]::NewGuid().ToString('N'))
    try {
        if ($sub -notmatch '^[a-zA-Z0-9][a-zA-Z0-9_-]*$') { throw 'invalid subdirectory' }
        $from = $skill.copies[0].from
        $root = Split-Path (Resolve-HomePath $from) -Parent
        foreach ($c in $skill.copies) {
            if ($c.from -ne $from -or (Split-Path $c.from -Leaf) -ne $sub -or
                (Split-Path $c.to -Leaf) -ne $sub -or $c.to -eq $from) { throw 'invalid copy mapping' }
        }
        $origin = Invoke-Git @('-C',$root,'remote','get-url','origin')
        if ($origin.Code -ne 0 -or $origin.Output -ne $skill.repo) { throw 'unexpected copy source' }
        $remote = Invoke-Git @('-C',$root,'ls-remote','--exit-code','origin','refs/heads/main')
        if ($remote.Code -ne 0 -or $remote.Output -notmatch '^([0-9a-f]{40})\s+refs/heads/main$') { throw 'cannot verify main' }
        $sha = $Matches[1]
        $local = Invoke-Git @('-C',$root,'rev-parse','refs/remotes/origin/main')
        if ($local.Code -ne 0 -or $local.Output -ne $sha) { throw 'source needs a successful fetch' }
        New-Item -ItemType Directory -Path $tmp -ErrorAction Stop | Out-Null
        $zip = Join-Path $tmp 'package.zip'
        $stage = Join-Path $tmp $sub
        $export = Invoke-Git @('-C',$root,'archive','--format=zip',"--output=$zip","$($sha):$sub")
        if ($export.Code -ne 0) { throw 'cannot export package' }
        Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop
        [IO.Compression.ZipFile]::ExtractToDirectory($zip,$stage)
        foreach ($required in 'SKILL.md','VERSION') {
            if (!(Test-Path -LiteralPath (Join-Path $stage $required) -PathType Leaf)) { throw 'incomplete package' }
        }
        $blocked = Get-ChildItem -LiteralPath $stage -Force -Recurse -ErrorAction Stop |
            Where-Object { $_.Name -match '^(\.env($|\.)|\.git$|__pycache__$|page_load\.js$|job\.json$|part\d+$|credentials\.json$|token\.json$)|\.(pyc|pem|pfx|mp4|mov|srt)$' }
        if ($blocked) { throw 'unexpected private or runtime files in archive' }
        foreach ($c in $skill.copies) { Sync-Copy $stage (Resolve-HomePath $c.to) }
    } catch {
        Write-Log 'ERROR' "Published copy failed ($sub): $($_.Exception.Message)"
    } finally {
        $parent = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')
        if ((Split-Path $tmp -Parent) -eq $parent -and (Split-Path $tmp -Leaf) -match '^skill-sync-[0-9a-f]{32}$' -and (Test-Path -LiteralPath $tmp)) {
            Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction Stop
        }
    }
}

# ---- main ----
if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
    Write-Log 'ERROR' 'git not found on PATH'
    exit 1
}
# Self-update: if skill-sync itself is a git clone, pull it first so the newest
# skills.json is used this run (script changes take effect on the next run).
if (Test-Path (Join-Path $PSScriptRoot '.git')) {
    if ($DryRun) { Write-Log 'DRY' "would git pull --ff-only in $PSScriptRoot" }
    else {
        $self = Invoke-Git @('-C', $PSScriptRoot, 'pull', '--ff-only', '-q')
        if ($self.Code -ne 0) { Write-Log 'WARN' "skill-sync self-update failed, using local copy: $($self.Output)" }
        else { Write-Log 'INFO' ("skill-sync at " + (Invoke-Git @('-C', $PSScriptRoot, 'rev-parse', '--short', 'HEAD')).Output) }
    }
}
if (-not (Test-Path $Config)) { Write-Log 'ERROR' "config not found: $Config"; exit 1 }
$cfg = Get-Content $Config -Raw -Encoding UTF8 | ConvertFrom-Json

Write-Log 'INFO' ("==== skill sync start on {0}{1} ====" -f $env:COMPUTERNAME, $(if ($DryRun) { ' (dry run)' } else { '' }))

# Private packages are opt-in via an owner-assigned topic; no private URLs in Git.
if ($cfg.privateTopic -eq 'blackbear-skill-sync' -and (Get-Command gh -ErrorAction SilentlyContinue)) {
    $login = gh api user --jq .login 2>$null
    if ($LASTEXITCODE -eq 0 -and $login -eq 'prayer168') {
        $privateNames = @(gh repo list prayer168 --visibility private --topic $cfg.privateTopic --limit 100 --json name --jq '.[].name' 2>$null)
        if ($LASTEXITCODE -ne 0) { Write-Log 'WARN' 'Private discovery unavailable; keeping local packages.' }
        else {
            foreach ($name in $privateNames) {
                if ($name -notmatch '^[a-z0-9][a-z0-9_-]{0,63}$' -or $name -in $cfg.skills.name) { continue }
                $targets = @()
                foreach ($agent in @('.codex','.claude')) {
                    $path = "~/${agent}/skills/$name"
                    $localPath = Resolve-HomePath $path
                    if ((Test-Path -LiteralPath $localPath) -and !(Test-Path -LiteralPath (Join-Path $localPath '.git'))) {
                        Write-Log 'WARN' "Keeping unmanaged private package: $localPath"
                        continue
                    }
                    $targets += $path
                }
                $cfg.skills += [pscustomobject]@{ name=$name; repo="https://github.com/prayer168/$name.git"; targets=$targets; copies=@() }
            }
        }
    }
}
# Optional local aliases: only existing, clean Git clones of a configured target.
# Never create alias directories or register their names in the shared config.
$aliases = Join-Path $HOME '.config/skill-sync/existing-targets.json'
if (Test-Path -LiteralPath $aliases -PathType Leaf) {
    try {
        $entries = Get-Content -LiteralPath $aliases -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        foreach ($entry in $entries) {
            $matchesByName = @($cfg.skills | Where-Object { $_.name -eq $entry.source })
            if ($matchesByName.Count -ne 1) { continue }
            $owner = $matchesByName[0]
            $target = [string]$entry.target
            if ($target -notmatch '^~/(?:\.claude|\.agents|\.codex|\.gemini/config)/skills/[a-zA-Z0-9][a-zA-Z0-9_-]*$') {
                Write-Log 'ERROR' 'Invalid local alias path; skipped'
                continue
            }
            if ($cfg.skills.targets -contains $target) { continue }
            $dir = Resolve-HomePath $target
            if (!(Test-Path -LiteralPath (Join-Path $dir '.git') -PathType Container)) { continue }
            if ((Get-Item -Force -LiteralPath $dir).Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
            $url = Invoke-Git @('-C',$dir,'remote','get-url','origin')
            $branch = Invoke-Git @('-C',$dir,'branch','--show-current')
            if ($url.Code -ne 0 -or $url.Output -ne $owner.repo -or $branch.Output -ne 'main') {
                Write-Log 'WARN' 'Local alias origin or branch differs; kept as is'
                continue
            }
            $owner.targets = @($owner.targets) + $target
        }
    } catch { Write-Log 'ERROR' 'Cannot load local skill aliases; check local config' }
}

foreach ($skill in $cfg.skills) {
    Write-Log 'INFO' "-- $($skill.name)"
    foreach ($t in $skill.targets) { Sync-Target $skill.repo (Resolve-HomePath $t) }
    if ($skill.publishedSubdir) { Sync-PublishedCopies $skill }
    else {
        foreach ($c in $skill.copies) { Sync-Copy (Resolve-HomePath $c.from) (Resolve-HomePath $c.to) }
    }
    foreach ($t in $skill.targets) {
        $p = Resolve-HomePath $t
        $vf = Join-Path $p 'VERSION'
        if (Test-Path (Join-Path $p '.git')) {
            $v = if (Test-Path $vf) { (Get-Content $vf -TotalCount 1).Trim() } else { '?' }
            $c = (Invoke-Git @('-C', $p, 'log', '-1', '--format=%h %ad %s', '--date=short')).Output
            Write-Log 'INFO' "   $v  $c  <- $p"
        }
    }
}
# Existing non-Git packages are opt-in and never listed in the public manifest.
$registry = Join-Path $HOME '.config/skill-sync/packages.json'
if ($Config -eq (Join-Path $PSScriptRoot 'skills.json') -and (Test-Path -LiteralPath $registry -PathType Leaf)) {
    try {
        $options = @('-B','-X','utf8',(Join-Path $PSScriptRoot 'sync-installed.py'))
        if ($DryRun) { $options += '--dry-run' }
        $counts = & python @options
        $code = $LASTEXITCODE
        $summary = $counts | ConvertFrom-Json -ErrorAction Stop
        Write-Log 'INFO' "Registered packages: $counts"
        if ($summary.kept) { $script:Kept.Add("Registered packages kept: $($summary.kept)") }
        if ($summary.updated) { $script:Updated.Add("Registered packages updated: $($summary.updated)") }
        if ($code -ne 0 -or $null -eq $summary.current) { throw 'Package verification failed' }
    } catch { Write-Log 'ERROR' 'Check registered packages, Python and local sync report' }
}
Write-Log 'INFO' "==== done, $script:Errors error(s), $($script:Kept.Count) kept with local changes ===="
if (-not $DryRun) {
    # Machine-readable result for daily-sync.ps1
    $res = [ordered]@{
        time    = (Get-Date -Format 's')
        errors  = [string[]]$script:ErrorList.ToArray()
        kept    = [string[]]$script:Kept.ToArray()
        updated = [string[]]$script:Updated.ToArray()
    }
    [IO.File]::WriteAllText((Join-Path $logDir 'sync-latest.json'), ($res | ConvertTo-Json -Depth 4), (New-Object System.Text.UTF8Encoding($false)))
}
if ($script:Errors -gt 0) { exit 1 } else { exit 0 }
