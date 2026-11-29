# Copyright LifeEXE. All Rights Reserved.
# Updates devops_ue (usually the project's git submodule) from its remote: fetch, show the incoming commits and what
# they change (skills, devops_data templates, scripts), move devops_ue (detached checkout for a submodule, fast-forward
# for a clone on a branch), update the docs submodules that are already initialized, optionally commit the new
# devops_ue commit in the project, and check whether the installed skills are stale.
#   update_devops.ps1 -WhatIf                     # only show: incoming commits and changed areas, nothing moves
#   update_devops.ps1                             # move devops_ue to the remote branch
#   update_devops.ps1 -Commit                     # ... and commit the devops_ue entry in the project (no push)
#   update_devops.ps1 -Ref v1.2                   # a branch, tag or commit instead of the default branch
#   update_devops.ps1 -ProjectDir C:\Game         # project that holds devops_ue (default: current folder)
#   update_devops.ps1 -DevopsRoot C:\Tools\devops_ue
# Branch by default: the "branch" of the submodule in .gitmodules, otherwise the remote default branch.
# Exit code 1 on an error.
[CmdletBinding()]
param(
    [string]$ProjectDir = '',
    [string]$DevopsRoot = '',
    [string]$Ref = '',
    [switch]$Commit,
    [switch]$NoSkillsCheck,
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
function Get-GitValue([string]$Dir, [string[]]$Arguments) {
    $out = Invoke-Git $Dir $Arguments
    if ($LASTEXITCODE -ne 0) { return '' }
    return "$($out | Select-Object -First 1)".Trim()
}
function Get-Short([string]$Sha) { if ($Sha.Length -ge 7) { $Sha.Substring(0, 7) } else { $Sha } }

# ---------------------------------------------------------------------------------------------
Write-Step 'devops_ue'
if (-not (Get-Command git -ErrorAction SilentlyContinue)) { throw 'git not found' }
if (-not $ProjectDir) { $ProjectDir = (Get-Location).Path }
$ProjectDir = (Resolve-Path -LiteralPath $ProjectDir).Path

if (-not $DevopsRoot) {
    $candidates = @(
        (Join-Path $ProjectDir 'devops_ue'),               # <project>\devops_ue
        $ProjectDir,                                       # run inside devops_ue itself
        (Join-Path $PSScriptRoot '..\..\..'),              # devops_ue\skills\ue-update-devops\scripts
        (Join-Path $PSScriptRoot '..\..\..\..\devops_ue')  # <project>\.claude\skills\ue-update-devops\scripts
    )
    $pathFile = Join-Path $PSScriptRoot '..\devops_source.txt'  # written by install_skills.bat for global installs
    if (Test-Path -LiteralPath $pathFile) { $candidates += ([IO.File]::ReadAllText($pathFile).Trim()) }
    $DevopsRoot = $candidates | Where-Object { Test-DevopsRoot $_ } | Select-Object -First 1
    if (-not $DevopsRoot) { throw "devops_ue not found (looked in $ProjectDir\devops_ue, next to this skill and in devops_source.txt). Pass -DevopsRoot." }
}
if (-not (Test-DevopsRoot $DevopsRoot)) { throw "Not a devops_ue folder: $DevopsRoot" }
$DevopsRoot = (Resolve-Path -LiteralPath $DevopsRoot).Path.TrimEnd('\')
if ((Get-GitValue $DevopsRoot @('rev-parse', '--is-inside-work-tree')) -ne 'true') { throw "$DevopsRoot is not a git checkout; update it by hand" }

# the project repository that holds devops_ue as a submodule (empty for a plain clone)
$superproject = Get-GitValue $DevopsRoot @('rev-parse', '--show-superproject-working-tree')
$rel = ''
if ($superproject) {
    # [IO.Path]::GetRelativePath is .NET Core only - Windows PowerShell 5.1 has no such method
    $superproject = [IO.Path]::GetFullPath($superproject).TrimEnd('\')
    $rel = $DevopsRoot
    if ($rel.StartsWith($superproject + '\', [StringComparison]::OrdinalIgnoreCase)) { $rel = $rel.Substring($superproject.Length + 1) }
    $rel = $rel.Replace('\', '/')
}
$currentBranch = Get-GitValue $DevopsRoot @('symbolic-ref', '-q', '--short', 'HEAD')
$oldHead = Get-GitValue $DevopsRoot @('rev-parse', 'HEAD')
Write-Host "devops_ue: $DevopsRoot ($(if ($superproject) { "submodule '$rel' of $superproject" } else { 'standalone clone' }))"
Write-Host "now at:    $(Get-Short $oldHead)$(if ($currentBranch) { " on branch $currentBranch" } else { ' (detached)' })  $(Get-GitValue $DevopsRoot @('log', '-1', '--format=%s'))"

$dirty = @(Invoke-Git $DevopsRoot @('status', '--porcelain', '--ignore-submodules=all') | Where-Object { $_ })
if ($dirty) {
    Write-Host ($dirty -join "`n")
    if ($WhatIf) { Write-Host 'WARNING: devops_ue has local changes (above): the real run will stop here. Commit/stash them first.' -ForegroundColor Yellow }
    else { throw 'devops_ue has local changes (above). Commit/stash them first.' }
}

# ---------------------------------------------------------------------------------------------
Write-Step 'Fetching'
$out = Invoke-Git $DevopsRoot @('fetch', '--tags', '--prune', 'origin')
if ($LASTEXITCODE -ne 0) { Write-Host ($out -join "`n"); throw 'git fetch origin failed (no network?)' }

$branch = ''
if (-not $Ref) {
    if ($superproject) {
        $name = "$(Invoke-Git $superproject @('config', '-f', '.gitmodules', '--get-regexp', '^submodule\..*\.path$') | Where-Object { $_ -match "\s$([regex]::Escape($rel))$" } | Select-Object -First 1)"
        if ($name -match '^submodule\.(.+)\.path\s') { $branch = Get-GitValue $superproject @('config', '-f', '.gitmodules', "submodule.$($Matches[1]).branch") }
    }
    if (-not $branch) {
        $sym = Invoke-Git $DevopsRoot @('ls-remote', '--symref', 'origin', 'HEAD') | Where-Object { $_ -match '^ref: refs/heads/(\S+)\s+HEAD' } | Select-Object -First 1
        if ($sym -match '^ref: refs/heads/(\S+)') { $branch = $Matches[1] }
    }
    if (-not $branch) { throw 'Cannot find the remote default branch of devops_ue. Pass -Ref <branch|tag|commit>.' }
    $Ref = $branch
}
# a remote branch, a tag or a commit
$target = ''
foreach ($try in @("refs/remotes/origin/$Ref", "refs/tags/$Ref", $Ref)) {
    $target = Get-GitValue $DevopsRoot @('rev-parse', '--verify', '-q', "$try^{commit}")
    if ($target) { break }
}
if (-not $target) { throw "'$Ref' is not a branch, tag or commit of origin" }
Write-Host "target:    $Ref = $(Get-Short $target)  $(Get-GitValue $DevopsRoot @('log', '-1', '--format=%s', $target))"

$incoming = @(Invoke-Git $DevopsRoot @('log', '--oneline', '--no-decorate', "HEAD..$target") | Where-Object { $_ })
$behind = @(Invoke-Git $DevopsRoot @('log', '--oneline', '--no-decorate', "$target..HEAD") | Where-Object { $_ })
if ($behind.Count) {
    # commits of HEAD that the target lacks: unpushed local work, or simply a move back / to another branch
    $onRemote = @(Invoke-Git $DevopsRoot @('branch', '-r', '--contains', 'HEAD') | Where-Object { $_ })
    if (-not $onRemote) { throw "devops_ue has $($behind.Count) commit(s) that are on no remote branch (unpushed work). Push them first." }
    Write-Host "NOTE: the target does not contain $($behind.Count) commit(s) of the current devops_ue - this moves it back / sideways." -ForegroundColor Yellow
}
Write-Host "$($incoming.Count) new commit(s):"
$incoming | Select-Object -First 30 | ForEach-Object { Write-Host "  $_" }
if ($incoming.Count -gt 30) { Write-Host "  ... and $($incoming.Count - 30) more" }

# what the update changes, by area
$changed = @()
if ($target -ne $oldHead) { $changed = @(Invoke-Git $DevopsRoot @('diff', '--name-only', '--no-renames', $oldHead, $target) | Where-Object { $_ }) }
$changedSkills = @($changed | Where-Object { $_ -match '^skills/(ue-[^/]+)/' } | ForEach-Object { $Matches[1] } | Sort-Object -Unique)
$skillsChanged = [bool]($changed | Where-Object { $_ -like 'skills/*' })
if ($changed) {
    Write-Host "`nChanged files: $($changed.Count)"
    $changed | ForEach-Object { if ($_ -match '^([^/]+)/') { $Matches[1] + '/' } else { $_ } } | Group-Object | Sort-Object Count -Descending |
        ForEach-Object { Write-Host ('  {0,-28} {1}' -f $_.Name, $_.Count) }
    if ($changedSkills) { Write-Host "Skills changed: $($changedSkills -join ', ')" }
    if ($changed | Where-Object { $_ -like 'devops_data/*' }) {
        Write-Host 'NOTE: devops_data templates changed - the project''s own copies (devops_data\config.bat etc.) are not updated by this; compare them by hand if needed.' -ForegroundColor Yellow
    }
}

# ---------------------------------------------------------------------------------------------
$newHead = $oldHead
if ($WhatIf) {
    Write-Host "`n[WhatIf] devops_ue would move $(Get-Short $oldHead) -> $(Get-Short $target). Nothing changed."
}
elseif ($target -eq $oldHead) {
    Write-Host "`ndevops_ue is up to date."
}
else {
    Write-Step 'Updating devops_ue'
    if ($currentBranch) {
        # a clone on a branch: only fast-forward, never rewrite the user's branch
        $isAncestor = $true
        $null = Invoke-Git $DevopsRoot @('merge-base', '--is-ancestor', 'HEAD', $target); if ($LASTEXITCODE -ne 0) { $isAncestor = $false }
        if (-not $isAncestor) { throw "devops_ue is on branch '$currentBranch' and $Ref is not ahead of it; switch it by hand (git -C `"$DevopsRoot`" checkout ...)." }
        $out = Invoke-Git $DevopsRoot @('merge', '--ff-only', $target)
    }
    else { $out = Invoke-Git $DevopsRoot @('checkout', '--detach', $target) }   # a submodule (detached HEAD)
    if ($LASTEXITCODE -ne 0) { Write-Host ($out -join "`n"); throw 'Updating devops_ue failed' }
    $newHead = Get-GitValue $DevopsRoot @('rev-parse', 'HEAD')
    Write-Host "devops_ue: $(Get-Short $oldHead) -> $(Get-Short $newHead)" -ForegroundColor Green

    # docs themes / filter: update only the submodules that are already initialized (ue-docs fetches the rest when needed)
    $nested = @(Invoke-Git $DevopsRoot @('submodule', 'status') | Where-Object { $_ -match '^[ +U]' })
    if ($nested) {
        $out = Invoke-Git $DevopsRoot @('submodule', 'update', '--recursive')
        if ($LASTEXITCODE -ne 0) { Write-Host ($out -join "`n"); Write-Host 'WARNING: updating the docs submodules failed (see above).' -ForegroundColor Yellow }
        else { Write-Host "docs submodules updated: $($nested.Count)" }
    }
}

# ---------------------------------------------------------------------------------------------
if ($superproject) {
    Write-Step 'Project'
    $recorded = ''
    $tree = "$(Invoke-Git $superproject @('ls-tree', 'HEAD', '--', $rel) | Select-Object -First 1)"
    if ($tree -match '^\d+\s+commit\s+([0-9a-f]+)') { $recorded = $Matches[1] }
    $shownHead = $(if ($WhatIf) { $target } else { $newHead })
    $recordedText = $(if ($recorded) { Get-Short $recorded } else { 'nothing' })
    if (-not $recorded) {
        $staged = "$(Invoke-Git $superproject @('ls-files', '--stage', '--', $rel) | Select-Object -First 1)"
        $stagedText = $(if ($staged -match '^160000\s+([0-9a-f]+)') { " (staged: $(Get-Short $Matches[1]))" } else { '' })
        Write-Host "NOTE: devops_ue is not committed in the project yet$stagedText." -ForegroundColor Yellow
    }
    if ($recorded -eq $shownHead) { Write-Host "The project already records devops_ue at $recordedText." }
    else {
        Write-Host "The project records devops_ue at $recordedText; devops_ue $(if ($WhatIf) { 'would be' } else { 'is' }) at $(Get-Short $shownHead)."
        if ($WhatIf) { if ($Commit) { Write-Host '[WhatIf] the devops_ue entry would be committed in the project.' } }
        elseif ($Commit) {
            $msg = $(if ($recorded) { "Update devops_ue $(Get-Short $recorded) -> $(Get-Short $newHead)" } else { "Add devops_ue at $(Get-Short $newHead)" })
            # a pathspec commits only devops_ue, whatever else is staged in the project
            $out = Invoke-Git $superproject @('commit', '-m', $msg, '--', $rel)
            if ($LASTEXITCODE -ne 0) { Write-Host ($out -join "`n"); throw 'Committing devops_ue in the project failed' }
            Write-Host "Committed in the project: $msg (not pushed)" -ForegroundColor Green
        }
        else { Write-Host "Not committed: git -C `"$superproject`" commit -m `"Update devops_ue`" -- $rel  (or run with -Commit)" }
    }
}

# ---------------------------------------------------------------------------------------------
if (-not $NoSkillsCheck -and -not $WhatIf) {
    Write-Step 'Installed skills'
    $projectRoot = $(if ($superproject) { $superproject } else { Split-Path -Parent $DevopsRoot })
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $DevopsRoot 'skills\check_skills.ps1') -ProjectDir $projectRoot
    if ($LASTEXITCODE -ne 0) { Write-Host 'Installed skills are older than devops_ue: run /ue-update-skills -NoPull (or devops_ue\skills\install_skills.bat).' -ForegroundColor Yellow }
    $global:LASTEXITCODE = 0
}
elseif ($WhatIf -and $skillsChanged) {
    Write-Host "`nThe update changes skills: after it reinstall them (/ue-update-skills -NoPull)."
}

Write-Host "`nTime: $([int]$ScriptTimer.Elapsed.TotalSeconds) s"
exit 0
