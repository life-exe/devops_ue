# Copyright LifeEXE. All Rights Reserved.
# Compares installed skills (Claude Code .claude\skills, Codex/OpenCode/Antigravity .agents\skills, Antigravity
# ~\.gemini\antigravity\skills, OpenCode .opencode\commands and ~\.config\opencode\commands) with devops_ue\skills.
#   check_skills.ps1                       # user copies + copies of the project that holds this devops_ue
#   check_skills.ps1 -ProjectDir C:\Game   # another project
# Exit code 1 when an installed copy differs (stale), 0 otherwise.
[CmdletBinding()]
param([string]$ProjectDir = '')

$ErrorActionPreference = 'Stop'
$skillsSrc = $PSScriptRoot
if (-not $ProjectDir) { $ProjectDir = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path }

# SHA256 that ignores CRLF/LF differences in text files (core.autocrlf differs between machines)
function Get-ContentHash([string]$Path) {
    $bytes = [IO.File]::ReadAllBytes($Path)
    if ([Array]::IndexOf($bytes, [byte]0) -lt 0) { $bytes = [Text.Encoding]::UTF8.GetBytes([Text.Encoding]::UTF8.GetString($bytes).Replace("`r`n", "`n")) }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '') } finally { $sha.Dispose() }
}
function Get-SkillFileHashes([string]$Dir) {
    $root = (Resolve-Path -LiteralPath $Dir).Path.TrimEnd('\')
    $map = @{}
    foreach ($f in Get-ChildItem -LiteralPath $root -Recurse -File -Force) {
        if ($f.Name -eq 'devops_source.txt' -or $f.FullName -match '\\__pycache__\\') { continue }
        $map[$f.FullName.Substring($root.Length + 1)] = (Get-ContentHash $f.FullName)
    }
    return $map
}

$locations = @(
    @{ Name = 'user claude'; Dir = Join-Path $env:USERPROFILE '.claude\skills' },
    @{ Name = 'user agents'; Dir = Join-Path $env:USERPROFILE '.agents\skills' },
    @{ Name = 'user antigravity'; Dir = Join-Path $env:USERPROFILE '.gemini\antigravity\skills' },
    @{ Name = 'project claude'; Dir = Join-Path $ProjectDir '.claude\skills' },
    @{ Name = 'project agents'; Dir = Join-Path $ProjectDir '.agents\skills' }
)

$opencodeLocations = @(
    @{ Name = 'user opencode'; Dir = Join-Path $env:USERPROFILE '.config\opencode\commands'; Prefix = '~/.agents/skills' },
    @{ Name = 'project opencode'; Dir = Join-Path $ProjectDir '.opencode\commands'; Prefix = '.agents/skills' }
)

function Get-ExpectedOpenCodeCommand([string]$SkillMdPath, [string]$SkillName, [string]$Prefix) {
    $lines = [IO.File]::ReadAllLines($SkillMdPath, [Text.Encoding]::UTF8)
    $endIdx = -1
    for ($i = 1; $i -lt $lines.Count; $i++) { if ($lines[$i].Trim() -eq '---') { $endIdx = $i; break } }
    $descLines = New-Object System.Collections.Generic.List[string]
    for ($i = 1; $i -lt $endIdx; $i++) {
        if ($lines[$i] -match '^description:') {
            $descLines.Add($lines[$i])
            $j = $i + 1
            while ($j -lt $endIdx -and ($lines[$j].StartsWith(' ') -or $lines[$j].StartsWith("`t"))) { $descLines.Add($lines[$j]); $j++ }
            break
        }
    }
    $targetPath = "$($Prefix.TrimEnd('/'))/$SkillName/SKILL.md"
    $parts = @('---') + $descLines.ToArray() + @('---', '', "Read and follow ``$targetPath`` verbatim.", '', '$ARGUMENTS')
    return ($parts -join "`n") + "`n"
}

$stale = 0
$rows = foreach ($skill in Get-ChildItem -LiteralPath $skillsSrc -Directory | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'SKILL.md') }) {
    $srcHashes = Get-SkillFileHashes $skill.FullName
    foreach ($loc in $locations) {
        $dst = Join-Path $loc.Dir $skill.Name
        if (-not (Test-Path -LiteralPath $dst)) { continue }
        $dstHashes = Get-SkillFileHashes $dst
        $changed = @($srcHashes.Keys | Where-Object { $dstHashes.ContainsKey($_) -and $dstHashes[$_] -ne $srcHashes[$_] })
        $missing = @($srcHashes.Keys | Where-Object { -not $dstHashes.ContainsKey($_) })
        $extra = @($dstHashes.Keys | Where-Object { -not $srcHashes.ContainsKey($_) })
        $ok = ($changed.Count + $missing.Count + $extra.Count) -eq 0
        if (-not $ok) { $stale++ }
        $details = @()
        if ($changed) { $details += "changed: $($changed -join ', ')" }
        if ($missing) { $details += "missing: $($missing -join ', ')" }
        if ($extra) { $details += "extra: $($extra -join ', ')" }
        [pscustomobject]@{ Skill = $skill.Name; Where = $loc.Name; State = $(if ($ok) { 'same' } else { 'STALE' }); Details = ($details -join '; '); Path = $dst }
    }
    foreach ($oc in $opencodeLocations) {
        $dst = Join-Path $oc.Dir "$($skill.Name).md"
        if (-not (Test-Path -LiteralPath $dst)) { continue }
        $expected = Get-ExpectedOpenCodeCommand (Join-Path $skill.FullName 'SKILL.md') $skill.Name $oc.Prefix
        $actual = ([IO.File]::ReadAllText($dst, [Text.Encoding]::UTF8)).Replace("`r`n", "`n")
        $ok = ($actual -eq $expected)
        if (-not $ok) { $stale++ }
        [pscustomobject]@{ Skill = $skill.Name; Where = $oc.Name; State = $(if ($ok) { 'same' } else { 'STALE' }); Details = $(if ($ok) { '' } else { "changed: $($skill.Name).md" }); Path = $dst }
    }
}

if (-not $rows) { Write-Host 'No installed copies of devops_ue skills found.'; exit 0 }
$rows | Format-Table Skill, Where, State, Details -AutoSize -Wrap | Out-String -Width 220 | Write-Host
if ($stale -gt 0) {
    Write-Host "WARNING: $stale installed skill copies differ from $skillsSrc." -ForegroundColor Yellow
    Write-Host '  Reinstall: devops_ue\skills\install_skills.bat global|project [claude|codex|opencode|antigravity|all]' -ForegroundColor Yellow
    exit 1
}
Write-Host "All installed copies match $skillsSrc." -ForegroundColor Green
exit 0
