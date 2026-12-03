# Copyright LifeEXE. All Rights Reserved.
# Generates thin OpenCode slash-command wrappers (<CommandsDir>\<skill>.md) pointing to .agents/skills/<skill>/SKILL.md.
#   sync_opencode_commands.ps1 -SkillsSrc <devops_ue\skills> -CommandsDir <target> -SkillPathPrefix ".agents/skills"
#   sync_opencode_commands.ps1 -SkillsSrc <devops_ue\skills> -CommandsDir <target> -SkillPathPrefix "~/.agents/skills"
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$SkillsSrc,
    [Parameter(Mandatory = $true)][string]$CommandsDir,
    [string]$SkillPathPrefix = '.agents/skills',
    [switch]$Check
)

$ErrorActionPreference = 'Stop'

function Get-OpenCodeCommandContent([string]$SkillMdPath, [string]$SkillName, [string]$Prefix) {
    $lines = [IO.File]::ReadAllLines($SkillMdPath, [Text.Encoding]::UTF8)
    if ($lines.Count -lt 3 -or $lines[0].Trim() -ne '---') {
        throw "Missing YAML frontmatter in $SkillMdPath"
    }
    $endIdx = -1
    for ($i = 1; $i -lt $lines.Count; $i++) {
        if ($lines[$i].Trim() -eq '---') { $endIdx = $i; break }
    }
    if ($endIdx -lt 0) { throw "Unterminated YAML frontmatter in $SkillMdPath" }

    $descLines = New-Object System.Collections.Generic.List[string]
    for ($i = 1; $i -lt $endIdx; $i++) {
        if ($lines[$i] -match '^description:') {
            $descLines.Add($lines[$i])
            $j = $i + 1
            while ($j -lt $endIdx -and ($lines[$j].StartsWith(' ') -or $lines[$j].StartsWith("`t"))) {
                $descLines.Add($lines[$j])
                $j++
            }
            break
        }
    }
    if ($descLines.Count -eq 0) { throw "Missing description in $SkillMdPath" }

    $targetPath = "$($Prefix.TrimEnd('/'))/$SkillName/SKILL.md"
    $parts = @(
        '---'
        $descLines
        '---'
        ''
        "Read and follow ``$targetPath`` verbatim."
        ''
        '$ARGUMENTS'
    )
    return ($parts -join "`n") + "`n"
}

$skills = @(Get-ChildItem -LiteralPath $SkillsSrc -Directory | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'SKILL.md') } | Sort-Object Name)

if ($Check) {
    $stale = 0
    foreach ($s in $skills) {
        $dst = Join-Path $CommandsDir "$($s.Name).md"
        if (-not (Test-Path -LiteralPath $dst)) { continue }
        $expected = Get-OpenCodeCommandContent (Join-Path $s.FullName 'SKILL.md') $s.Name $SkillPathPrefix
        $actual = ([IO.File]::ReadAllText($dst, [Text.Encoding]::UTF8)).Replace("`r`n", "`n")
        if ($actual -ne $expected) {
            Write-Host "STALE: $dst" -ForegroundColor Yellow
            $stale++
        }
    }
    exit $(if ($stale -gt 0) { 1 } else { 0 })
}

if (-not (Test-Path -LiteralPath $CommandsDir)) {
    New-Item -ItemType Directory -Path $CommandsDir -Force | Out-Null
}
$utf8NoBom = New-Object Text.UTF8Encoding($false)
foreach ($s in $skills) {
    $content = Get-OpenCodeCommandContent (Join-Path $s.FullName 'SKILL.md') $s.Name $SkillPathPrefix
    $dst = Join-Path $CommandsDir "$($s.Name).md"
    [IO.File]::WriteAllText($dst, $content, $utf8NoBom)
}
Write-Host "OpenCode commands installed to `"$CommandsDir`""
