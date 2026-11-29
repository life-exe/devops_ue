# Copyright LifeEXE. All Rights Reserved.
# Updates devops_ue (git fetch + fast-forward / detached checkout of the remote branch) and reinstalls the devops_ue
# skills into every place where they are already installed (Claude Code .claude\skills, Codex/OpenCode/Antigravity
# .agents\skills, Antigravity ~\.gemini\antigravity\skills; user and project), then runs check_skills.ps1.
#   update_skills.ps1 -WhatIf                     # only show: incoming commits, where the skills are installed
#   update_skills.ps1                             # update devops_ue and reinstall the skills
#   update_skills.ps1 -NoPull                     # only reinstall from the current devops_ue
#   update_skills.ps1 -ProjectDir C:\Game         # project that holds devops_ue (default: current folder)
#   update_skills.ps1 -DevopsRoot C:\Tools\devops_ue
# Exit code 1 on an error or when check_skills.ps1 still finds stale copies.
[CmdletBinding()]
param(
    [string]$ProjectDir = '',
    [string]$DevopsRoot = '',
    [switch]$NoPull,
    [switch]$WhatIf
)

$ErrorActionPreference = 'Stop'
$ScriptTimer = [Diagnostics.Stopwatch]::StartNew()

function Write-Step([string]$Text) { Write-Host "`n== $Text" -ForegroundColor Cyan }
function Test-DevopsRoot([string]$Dir) {
    $Dir -and (Test-Path -LiteralPath (Join-Path $Dir 'setup.bat')) -and (Test-Path -LiteralPath (Join-Path $Dir 'skills\install_skills.bat'))
}
# git without throwing on stderr; returns the output lines, $LASTEXITCODE is kept
function Invoke-Git([string]$Dir, [string[]]$Arguments) {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { return @(& git -C $Dir @Arguments 2>&1 | ForEach-Object { "$_" }) }
    finally { $ErrorActionPreference = $prev }
}

# ---------------------------------------------------------------------------------------------
Write-Step 'devops_ue'
if (-not $ProjectDir) { $ProjectDir = (Get-Location).Path }
$ProjectDir = (Resolve-Path -LiteralPath $ProjectDir).Path

if (-not $DevopsRoot) {
    $candidates = @(
        (Join-Path $ProjectDir 'devops_ue'),               # <project>\devops_ue
        $ProjectDir,                                       # run inside devops_ue itself
        (Join-Path $PSScriptRoot '..\..\..'),              # devops_ue\skills\ue-update-skills\scripts
        (Join-Path $PSScriptRoot '..\..\..\..\devops_ue')  # <project>\.claude\skills\ue-update-skills\scripts
    )
    $pathFile = Join-Path $PSScriptRoot '..\devops_source.txt'  # written by install_skills.bat for global installs
    if (Test-Path -LiteralPath $pathFile) { $candidates += ([IO.File]::ReadAllText($pathFile).Trim()) }
    $DevopsRoot = $candidates | Where-Object { Test-DevopsRoot $_ } | Select-Object -First 1
    if (-not $DevopsRoot) { throw "devops_ue not found (looked in $ProjectDir\devops_ue, next to this skill and in devops_source.txt). Pass -DevopsRoot." }
}
if (-not (Test-DevopsRoot $DevopsRoot)) { throw "Not a devops_ue folder: $DevopsRoot" }
$DevopsRoot = (Resolve-Path -LiteralPath $DevopsRoot).Path
$SkillsSrc = Join-Path $DevopsRoot 'skills'
# project = the folder that holds devops_ue (its .claude / .agents are the project copies)
$ProjectRoot = Split-Path -Parent $DevopsRoot
Write-Host "devops_ue: $DevopsRoot"
Write-Host "project:   $ProjectRoot"

# ---------------------------------------------------------------------------------------------
$oldHead = ''; $newHead = ''; $superproject = ''
if ($NoPull) { Write-Host 'Pull skipped (-NoPull).' }
else {
    Write-Step 'Updating devops_ue'
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) { throw 'git not found' }
    if ((Invoke-Git $DevopsRoot @('rev-parse', '--is-inside-work-tree')) -ne 'true') { throw "$DevopsRoot is not a git checkout; update it by hand or use -NoPull" }
    $superproject = "$(Invoke-Git $DevopsRoot @('rev-parse', '--show-superproject-working-tree'))".Trim()
    $dirty = @(Invoke-Git $DevopsRoot @('status', '--porcelain', '--ignore-submodules=all') | Where-Object { $_ })
    if ($dirty) {
        Write-Host ($dirty -join "`n")
        if ($WhatIf) { Write-Host 'WARNING: devops_ue has local changes (above): the real run will stop here. Commit/stash them or use -NoPull.' -ForegroundColor Yellow }
        else { throw "devops_ue has local changes (above). Commit/stash them or run with -NoPull." }
    }

    # branch: .gitmodules "branch" of the superproject, otherwise the remote default branch
    $branch = ''
    if ($superproject) {
        # [IO.Path]::GetRelativePath is .NET Core only - Windows PowerShell 5.1 has no such method
        $superFull = [IO.Path]::GetFullPath($superproject).TrimEnd('\')
        $rel = $DevopsRoot.TrimEnd('\')
        if ($rel.StartsWith($superFull + '\', [StringComparison]::OrdinalIgnoreCase)) { $rel = $rel.Substring($superFull.Length + 1) }
        $rel = $rel.Replace('\', '/')
        $name = "$(Invoke-Git $superproject @('config', '-f', '.gitmodules', '--get-regexp', '^submodule\..*\.path$') | Where-Object { $_ -match "\s$([regex]::Escape($rel))$" } | Select-Object -First 1)"
        if ($name -match '^submodule\.(.+)\.path\s') { $branch = "$(Invoke-Git $superproject @('config', '-f', '.gitmodules', "submodule.$($Matches[1]).branch"))".Trim() }
    }
    if (-not $branch) {
        $sym = Invoke-Git $DevopsRoot @('ls-remote', '--symref', 'origin', 'HEAD') | Where-Object { $_ -match '^ref: refs/heads/(\S+)\s+HEAD' } | Select-Object -First 1
        if ($sym -match '^ref: refs/heads/(\S+)') { $branch = $Matches[1] }
    }
    if (-not $branch) { throw 'Cannot find the remote branch of devops_ue (no network?). Use -NoPull to reinstall from the current files.' }

    $out = Invoke-Git $DevopsRoot @('fetch', 'origin', $branch)
    if ($LASTEXITCODE -ne 0) { Write-Host ($out -join "`n"); throw "git fetch origin $branch failed" }
    $oldHead = "$(Invoke-Git $DevopsRoot @('rev-parse', 'HEAD'))".Trim()
    $target = "$(Invoke-Git $DevopsRoot @('rev-parse', 'FETCH_HEAD'))".Trim()
    $incoming = @(Invoke-Git $DevopsRoot @('log', '--oneline', '--no-decorate', "HEAD..$target"))
    $local = @(Invoke-Git $DevopsRoot @('log', '--oneline', '--no-decorate', "$target..HEAD"))
    Write-Host "branch: origin/$branch, $($incoming.Count) new commit(s)"
    $incoming | Select-Object -First 30 | ForEach-Object { Write-Host "  $_" }
    if ($incoming.Count -gt 30) { Write-Host "  ... and $($incoming.Count - 30) more" }
    if ($local.Count) { throw "devops_ue has $($local.Count) commit(s) that are not on origin/$branch; push or reset them first, or use -NoPull." }

    if ($incoming.Count -eq 0) { Write-Host 'devops_ue is up to date.' }
    elseif ($WhatIf) { Write-Host "[WhatIf] devops_ue would be moved to origin/$branch" }
    else {
        $current = "$(Invoke-Git $DevopsRoot @('symbolic-ref', '-q', '--short', 'HEAD'))".Trim()
        if ($current) { $out = Invoke-Git $DevopsRoot @('merge', '--ff-only', $target) }   # a clone on a branch
        else { $out = Invoke-Git $DevopsRoot @('checkout', '--detach', $target) }         # a submodule (detached HEAD)
        if ($LASTEXITCODE -ne 0) { Write-Host ($out -join "`n"); throw 'Updating devops_ue failed' }
        $newHead = "$(Invoke-Git $DevopsRoot @('rev-parse', 'HEAD'))".Trim()
        Write-Host "devops_ue: $($oldHead.Substring(0, 7)) -> $($newHead.Substring(0, 7))" -ForegroundColor Green
    }
}

# ---------------------------------------------------------------------------------------------
Write-Step 'Installed skills'
$skills = @(Get-ChildItem -LiteralPath $SkillsSrc -Directory | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'SKILL.md') })
$names = $skills | ForEach-Object Name
$locations = @(
    [pscustomobject]@{ Name = 'user claude'; Dir = Join-Path $env:USERPROFILE '.claude\skills'; Global = $true },
    [pscustomobject]@{ Name = 'user agents'; Dir = Join-Path $env:USERPROFILE '.agents\skills'; Global = $true },
    [pscustomobject]@{ Name = 'user antigravity'; Dir = Join-Path $env:USERPROFILE '.gemini\antigravity\skills'; Global = $true },
    [pscustomobject]@{ Name = 'project claude'; Dir = Join-Path $ProjectRoot '.claude\skills'; Global = $false },
    [pscustomobject]@{ Name = 'project agents'; Dir = Join-Path $ProjectRoot '.agents\skills'; Global = $false }
)
# a location counts when at least one devops_ue skill is there
$targets = @(foreach ($loc in $locations) {
        $found = @($names | Where-Object { Test-Path -LiteralPath (Join-Path (Join-Path $loc.Dir $_) 'SKILL.md') })
        if (-not $found) { continue }
        $prevSource = ''
        $srcFile = Join-Path $loc.Dir "$($found[0])\devops_source.txt"
        if (Test-Path -LiteralPath $srcFile) { $prevSource = ([IO.File]::ReadAllText($srcFile)).Trim() }
        # skills that look like ours (ue-*) but are gone from devops_ue: reported, never deleted
        $orphans = @(Get-ChildItem -LiteralPath $loc.Dir -Directory -Filter 'ue-*' -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -notin $names -and (Test-Path -LiteralPath (Join-Path $_.FullName 'SKILL.md')) } | ForEach-Object Name)
        [pscustomobject]@{ Name = $loc.Name; Dir = $loc.Dir; Global = $loc.Global; Installed = $found.Count; New = $names.Count - $found.Count; PrevSource = $prevSource; Orphans = $orphans }
    })
if (-not $targets) {
    Write-Host 'No installed devops_ue skills found. Install them first: devops_ue\skills\install_skills.bat' -ForegroundColor Yellow
    exit 1
}
$targets | Format-Table Name, Dir, Installed, New, @{ n = 'devops_source'; e = { $_.PrevSource } } -AutoSize -Wrap | Out-String -Width 220 | Write-Host
foreach ($t in $targets) {
    if ($t.Global -and $t.PrevSource -and $t.PrevSource.TrimEnd('\') -ne $DevopsRoot.TrimEnd('\')) {
        Write-Host "NOTE: $($t.Name) was installed from $($t.PrevSource); it will point to $DevopsRoot now." -ForegroundColor Yellow
    }
    if ($t.Orphans) { Write-Host "NOTE: $($t.Name) has ue-* skills that devops_ue no longer has (kept): $($t.Orphans -join ', ')" -ForegroundColor Yellow }
}

if ($WhatIf) {
    Write-Host "`n[WhatIf] would reinstall $($names.Count) skills into $($targets.Count) location(s). Nothing changed."
    Write-Host "Time: $([int]$ScriptTimer.Elapsed.TotalSeconds) s"
    exit 0
}

# ---------------------------------------------------------------------------------------------
Write-Step 'Reinstalling'
foreach ($t in $targets) {
    foreach ($s in $skills) {
        $dst = Join-Path $t.Dir $s.Name
        & robocopy $s.FullName $dst /MIR /XD __pycache__ /NFL /NDL /NJH /NJS /NP | Out-Null
        if ($LASTEXITCODE -ge 8) { throw "robocopy failed ($LASTEXITCODE): $($s.FullName) -> $dst" }
        $srcFile = Join-Path $dst 'devops_source.txt'
        # global copies remember where devops_ue lives; project copies find it next to .claude / .agents
        if ($t.Global) { [IO.File]::WriteAllText($srcFile, "$DevopsRoot`r`n") }
        elseif (Test-Path -LiteralPath $srcFile) { Remove-Item -LiteralPath $srcFile -Force }
    }
    Write-Host "$($t.Name): $($skills.Count) skills -> $($t.Dir)"
}
$global:LASTEXITCODE = 0

# ---------------------------------------------------------------------------------------------
Write-Step 'Check'
& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $SkillsSrc 'check_skills.ps1') -ProjectDir $ProjectRoot
$checkCode = $LASTEXITCODE

Write-Step 'Next'
if ($newHead -and $superproject) {
    Write-Host "devops_ue moved to a new commit: commit it in the project when ready (git -C `"$superproject`" add devops_ue)."
}
Write-Host 'Restart your agent (Claude Code / Codex / OpenCode / Antigravity) to pick the updated skills up.'
Write-Host "Time: $([int]$ScriptTimer.Elapsed.TotalSeconds) s"
exit $checkCode
