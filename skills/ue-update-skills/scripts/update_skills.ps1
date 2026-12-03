# Copyright LifeEXE. All Rights Reserved.
# Updates devops_ue (ue-update-devops\scripts\update_devops.ps1: fetch + detached checkout / fast-forward of the
# remote branch) and reinstalls the devops_ue skills into every place where they are already installed (Claude Code
# .claude\skills, Codex/OpenCode/Antigravity .agents\skills, Antigravity ~\.gemini\antigravity\skills; user and
# project), then runs check_skills.ps1.
#   update_skills.ps1 -WhatIf                     # only show: incoming commits, where the skills are installed
#   update_skills.ps1                             # update devops_ue and reinstall the skills
#   update_skills.ps1 -Commit                     # ... and commit the new devops_ue entry in the project (no push)
#   update_skills.ps1 -NoPull                     # only reinstall from the current devops_ue
#   update_skills.ps1 -ProjectDir C:\Game         # project that holds devops_ue (default: current folder)
#   update_skills.ps1 -DevopsRoot C:\Tools\devops_ue
# Exit code 1 on an error or when check_skills.ps1 still finds stale copies.
[CmdletBinding()]
param(
    [string]$ProjectDir = '',
    [string]$DevopsRoot = '',
    [switch]$NoPull,
    [switch]$Commit,
    [switch]$WhatIf
)

$ErrorActionPreference = 'Stop'
$ScriptTimer = [Diagnostics.Stopwatch]::StartNew()

function Write-Step([string]$Text) { Write-Host "`n== $Text" -ForegroundColor Cyan }
function Test-DevopsRoot([string]$Dir) {
    $Dir -and (Test-Path -LiteralPath (Join-Path $Dir 'setup.bat')) -and (Test-Path -LiteralPath (Join-Path $Dir 'skills\install_skills.bat'))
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
# git part = ue-update-devops (the copy in devops_ue first: it is the freshest)
if ($NoPull) { Write-Host 'Pull skipped (-NoPull).' }
else {
    $updDevops = @((Join-Path $DevopsRoot 'skills\ue-update-devops\scripts\update_devops.ps1'),
        (Join-Path $PSScriptRoot '..\..\ue-update-devops\scripts\update_devops.ps1')) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    if (-not $updDevops) { throw 'ue-update-devops\scripts\update_devops.ps1 not found; use -NoPull' }
    $updArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $updDevops, '-DevopsRoot', $DevopsRoot, '-NoSkillsCheck')
    if ($Commit) { $updArgs += '-Commit' }
    if ($WhatIf) { $updArgs += '-WhatIf' }
    & powershell @updArgs
    if ($LASTEXITCODE -ne 0) { throw 'Updating devops_ue failed (see above). Fix it, or use -NoPull to reinstall from the current files.' }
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
$syncOpenCode = Join-Path $SkillsSrc 'sync_opencode_commands.ps1'
if (Test-Path -LiteralPath $syncOpenCode) {
    $ocTargets = @(
        @{ Name = 'user opencode'; Dir = Join-Path $env:USERPROFILE '.config\opencode\commands'; Prefix = '~/.agents/skills' },
        @{ Name = 'project opencode'; Dir = Join-Path $ProjectRoot '.opencode\commands'; Prefix = '.agents/skills' }
    )
    foreach ($oc in $ocTargets) {
        if (-not (Test-Path -LiteralPath $oc.Dir)) { continue }
        $hasOurs = @($names | Where-Object { Test-Path -LiteralPath (Join-Path $oc.Dir "$_.md") })
        if (-not $hasOurs) { continue }
        & powershell -NoProfile -ExecutionPolicy Bypass -File $syncOpenCode -SkillsSrc $SkillsSrc -CommandsDir $oc.Dir -SkillPathPrefix $oc.Prefix
        if ($LASTEXITCODE -ne 0) { throw "sync_opencode_commands.ps1 failed for $($oc.Dir)" }
    }
}
$global:LASTEXITCODE = 0

# ---------------------------------------------------------------------------------------------
Write-Step 'Check'
& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $SkillsSrc 'check_skills.ps1') -ProjectDir $ProjectRoot
$checkCode = $LASTEXITCODE

Write-Step 'Next'
Write-Host 'Restart your agent (Claude Code / Codex / OpenCode / Antigravity) to pick the updated skills up.'
Write-Host "Time: $([int]$ScriptTimer.Elapsed.TotalSeconds) s"
exit $checkCode
