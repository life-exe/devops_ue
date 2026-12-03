# Copyright LifeEXE. All Rights Reserved.
# Creates a new Unreal Engine project wired up with devops_ue.
#
# Example:
#   create_project.ps1 -ProjectName MyGame -ParentDir C:\Projects -Type Cpp `
#       -EnginePath "C:\Program Files\Epic Games\UE_5.9" -Template Empty `
#       -Copyright "Copyright MyCompany. All Rights Reserved."
#
# In place (folder prepared by hand: git init + git submodule add .../devops_ue):
#   create_project.ps1 -ProjectName MyGame -ProjectDir C:\Projects\MyGame ...
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ProjectName,
    # creates <ParentDir>\<ProjectName>
    [string]$ParentDir = '',
    # or the exact project folder; may already contain only .git, .gitmodules and devops_ue
    [string]$ProjectDir = '',
    [Parameter(Mandatory)][ValidateSet('Cpp', 'Blueprint')][string]$Type,
    [Parameter(Mandatory)][string]$EnginePath,
    # 'Empty' = blank project + empty /Game/Maps/MainLevel, otherwise an engine template folder name (TP_ThirdPerson, TP_TopDownBP, ...)
    [string]$Template = 'Empty',
    # genre variant of a template, like the "Variants" dropdown of the editor (ue_info.ps1 -Templates lists them). Its level becomes
    # the start map, its game mode the default one. Empty = the template's own default level.
    # C++ templates (Combat, Platforming, SideScrolling, Shooter, Horror, ...): the files of all variants are copied either way.
    # Blueprint templates (Combat, Platforming, SideScroller, All, ArenaShooter, ...): only the chosen variant's packs are copied;
    # "All" copies every pack and keeps the template's level.
    [string]$Variant = '',
    # C++ template: remove the obvious comments of the template sources while copying (strip_comments.ps1: banners, "Constructor",
    # "// stub", comments that only repeat the declaration name; informative ones stay)
    [switch]$StripComments,
    # C++ project: short class prefix (ShootThemUp -> STU, Firebreak -> FB): the game mode becomes A<Prefix>GameMode and the
    # template classes ATP_ThirdPersonCharacter -> A<Prefix>Character (module, API macro and targets keep the project name).
    # Empty = class names use the project name (AShootThemUpGameMode). Written to AGENTS.md for new classes.
    [string]$ClassPrefix = '',
    [Parameter(Mandatory)][string]$Copyright,
    [string]$CompanyName = '',
    [string]$EngineAssociation = '',
    # path to the local devops_ue repo (autodetected when empty)
    [string]$DevopsSource = '',
    [ValidateSet('Submodule', 'Copy')][string]$DevopsMode = 'Submodule',
    [string]$DevopsUrl = '',
    [switch]$SkipBuild,
    [switch]$SkipMainLevel,
    [switch]$Package
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'ue_common.ps1')

$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$Warnings = New-Object System.Collections.ArrayList

# --- step timing: every Write-Step starts a timed step, Write-Timing prints the table (also on failure) ---
$ScriptTimer = [Diagnostics.Stopwatch]::StartNew()
$StepTimes = New-Object System.Collections.ArrayList
$script:CurrentStep = $null
function Complete-Step {
    if ($script:CurrentStep) {
        [void]$StepTimes.Add([pscustomobject]@{ Step = $script:CurrentStep.Name; Time = $ScriptTimer.Elapsed - $script:CurrentStep.Start })
        $script:CurrentStep = $null
    }
}
function Write-Step([string]$Text) {
    Complete-Step
    $script:CurrentStep = [pscustomobject]@{ Name = $Text; Start = $ScriptTimer.Elapsed }
    Write-Host ''; Write-Host "==> $Text" -ForegroundColor Cyan
}
# final header: closes the last step without starting a new timed one
function Write-FinalStep([string]$Text) { Complete-Step; Write-Host ''; Write-Host "==> $Text" -ForegroundColor Cyan }
function Format-Duration([TimeSpan]$T) {
    if ($T.TotalHours -ge 1) { return '{0}h {1:D2}m {2:D2}s' -f [int][math]::Floor($T.TotalHours), $T.Minutes, $T.Seconds }
    if ($T.TotalMinutes -ge 1) { return '{0}m {1:D2}s' -f $T.Minutes, $T.Seconds }
    return '{0:N1}s' -f $T.TotalSeconds
}
function Write-Timing([string]$Result = 'total') {
    Complete-Step
    Write-Host ''; Write-Host 'Time:' -ForegroundColor Cyan
    foreach ($s in $StepTimes) { Write-Host ('  {0,-10} {1}' -f (Format-Duration $s.Time), $s.Step) }
    Write-Host ('  {0,-10} {1}' -f (Format-Duration $ScriptTimer.Elapsed), $Result) -ForegroundColor Green
}
trap { Write-Timing 'total (FAILED)'; break }
function Add-Warning([string]$Text) { [void]$Warnings.Add($Text); Write-Host "WARNING: $Text" -ForegroundColor Yellow }

# SHA256 that ignores CRLF/LF differences in text files (core.autocrlf differs between machines)
function Get-ContentHash([string]$Path) {
    $bytes = [IO.File]::ReadAllBytes($Path)
    if ([Array]::IndexOf($bytes, [byte]0) -lt 0) { $bytes = [Text.Encoding]::UTF8.GetBytes([Text.Encoding]::UTF8.GetString($bytes).Replace("`r`n", "`n")) }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '') } finally { $sha.Dispose() }
}
# warns when this copy of the skill (user/project install) differs from devops_ue\skills - a stale copy
function Test-SkillCopy([string]$DevopsRoot) {
    if (-not $DevopsRoot) { return }
    $skillDir = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path.TrimEnd('\')
    $name = Split-Path -Leaf $skillDir
    $src = Join-Path $DevopsRoot "skills\$name"
    if (-not (Test-Path -LiteralPath $src)) { return }
    $src = (Resolve-Path -LiteralPath $src).Path.TrimEnd('\')
    if ($src -eq $skillDir) { return }
    $list = {
        param($d)
        Get-ChildItem -LiteralPath $d -Recurse -File -Force |
            Where-Object { $_.Name -ne 'devops_source.txt' -and $_.FullName -notmatch '\\__pycache__\\' } |
            ForEach-Object { $_.FullName.Substring($d.Length + 1) + '|' + (Get-ContentHash $_.FullName) } |
            Sort-Object
    }
    if (Compare-Object @(& $list $src) @(& $list $skillDir)) {
        Add-Warning "This copy of the '$name' skill ($skillDir) differs from $src - reinstall: devops_ue\skills\install_skills.bat global|project (check: devops_ue\skills\check_skills.ps1)"
    }
}function Read-Text([string]$Path) { [IO.File]::ReadAllText($Path) }
function Write-Text([string]$Path, [string]$Text) {
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [IO.File]::WriteAllText($Path, $Text, $Utf8NoBom)
}

# Runs a process with a verbatim argument string (avoids PowerShell 5.1 native quoting issues).
function Invoke-Exe([string]$FilePath, [string]$Arguments) {
    $p = Start-Process -FilePath $FilePath -ArgumentList $Arguments -NoNewWindow -Wait -PassThru
    $p.WaitForExit()
    return $p.ExitCode
}

function Invoke-Bat([string]$BatPath, [string]$Arguments = '') {
    # stdin from nul so that `pause` in the scripts doesn't block
    return Invoke-Exe $env:ComSpec "/d /s /c `"`"$BatPath`" $Arguments < nul`""
}

# Sets key=value inside [section]; creates the section/key when missing.
function Set-IniValue([string]$Path, [string]$Section, [string]$Key, [string]$Value) {
    $lines = New-Object System.Collections.Generic.List[string]
    if (Test-Path -LiteralPath $Path) { $lines.AddRange([string[]]([IO.File]::ReadAllLines($Path))) }
    $header = "[$Section]"
    $start = -1
    for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i].Trim() -eq $header) { $start = $i; break } }
    if ($start -lt 0) {
        if ($lines.Count -gt 0 -and $lines[$lines.Count - 1].Trim() -ne '') { $lines.Add('') }
        $lines.Add($header); $lines.Add("$Key=$Value")
    }
    else {
        $end = $lines.Count
        for ($i = $start + 1; $i -lt $lines.Count; $i++) { if ($lines[$i].Trim() -match '^\[.+\]$') { $end = $i; break } }
        $replaced = $false
        for ($i = $start + 1; $i -lt $end; $i++) {
            if ($lines[$i] -match "^\s*$([regex]::Escape($Key))\s*=") { $lines[$i] = "$Key=$Value"; $replaced = $true; break }
        }
        if (-not $replaced) {
            $insertAt = $end
            while ($insertAt -gt $start + 1 -and $lines[$insertAt - 1].Trim() -eq '') { $insertAt-- }
            $lines.Insert($insertAt, "$Key=$Value")
        }
    }
    [IO.File]::WriteAllLines($Path, $lines, $Utf8NoBom)
}

# Adds a raw line (e.g. +MapsToCook=...) to [section] if it isn't there yet.
function Add-IniLine([string]$Path, [string]$Section, [string]$Line) {
    $lines = New-Object System.Collections.Generic.List[string]
    if (Test-Path -LiteralPath $Path) { $lines.AddRange([string[]]([IO.File]::ReadAllLines($Path))) }
    if ($lines -contains $Line) { return }
    $header = "[$Section]"
    $start = -1
    for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i].Trim() -eq $header) { $start = $i; break } }
    if ($start -lt 0) {
        if ($lines.Count -gt 0 -and $lines[$lines.Count - 1].Trim() -ne '') { $lines.Add('') }
        $lines.Add($header); $lines.Add($Line)
    }
    else {
        $end = $lines.Count
        for ($i = $start + 1; $i -lt $lines.Count; $i++) { if ($lines[$i].Trim() -match '^\[.+\]$') { $end = $i; break } }
        $insertAt = $end
        while ($insertAt -gt $start + 1 -and $lines[$insertAt - 1].Trim() -eq '') { $insertAt-- }
        $lines.Insert($insertAt, $Line)
    }
    [IO.File]::WriteAllLines($Path, $lines, $Utf8NoBom)
}

function Get-IniValue([string]$Path, [string]$Key) {
    if (-not (Test-Path -LiteralPath $Path)) { return '' }
    foreach ($l in [IO.File]::ReadAllLines($Path)) { if ($l -match "^\s*$([regex]::Escape($Key))\s*=\s*(.*)$") { return $Matches[1].Trim() } }
    return ''
}

# Template class names (the template name followed by an upper-case letter: TP_ThirdPersonCharacter, UTP_VehicleAdvUI)
# get the class prefix; the module name (TP_ThirdPerson.h, TP_THIRDPERSON_API, LogTP_ThirdPerson) is left to Replace-TemplateName.
function Replace-TemplateClassNames([string]$Text, [string]$From, [string]$Prefix) {
    if (-not $Prefix) { return $Text }
    return [regex]::Replace($Text, [regex]::Escape($From) + '(?=[A-Z])', $Prefix.Replace('$', '$$'))
}

function Replace-TemplateName([string]$Text, [string]$From, [string]$To) {
    $Text = $Text.Replace($From.ToUpperInvariant(), $To.ToUpperInvariant())
    $Text = $Text.Replace($From.ToLowerInvariant(), $To.ToLowerInvariant())
    return [regex]::Replace($Text, [regex]::Escape($From), $To.Replace('$', '$$'), 'IgnoreCase')
}

function Find-DevopsSource {
    $candidates = @(
        (Join-Path $PSScriptRoot '..\..\..'),            # devops_ue\skills\ue-create-project\scripts
        (Join-Path $PSScriptRoot '..\..\..\..\devops_ue') # <project>\.claude\skills\ue-create-project\scripts
    )
    $pathFile = Join-Path $PSScriptRoot '..\devops_source.txt'  # written by devops_ue\skills\install_skills.bat
    if (Test-Path -LiteralPath $pathFile) { $candidates += ([IO.File]::ReadAllText($pathFile).Trim()) }
    foreach ($c in $candidates) {
        if ($c -and (Test-Path -LiteralPath (Join-Path $c 'setup.bat')) -and (Test-Path -LiteralPath (Join-Path $c 'setup'))) {
            return (Resolve-Path -LiteralPath $c).Path
        }
    }
    return ''
}

# ---------------------------------------------------------------------------------------------
Write-Step 'Validating input'

if ($ProjectName -notmatch '^[A-Za-z][A-Za-z0-9_]{0,19}$') {
    throw "Invalid project name '$ProjectName': must start with a letter, contain only letters, digits or '_' and be at most 20 characters."
}
$EnginePath = (Resolve-Path -LiteralPath $EnginePath).Path.TrimEnd('\')
$engineInfo = Get-UnrealEngineInfo -Path $EnginePath
if (-not $engineInfo) { throw "Not an Unreal Engine 5 folder: $EnginePath" }
if (-not $EngineAssociation) { $EngineAssociation = Get-EngineAssociation -EnginePath $EnginePath }

if ($ProjectDir) {
    if (-not (Test-Path -LiteralPath $ProjectDir)) { New-Item -ItemType Directory -Force -Path $ProjectDir | Out-Null }
    $ProjectRoot = (Resolve-Path -LiteralPath $ProjectDir).Path.TrimEnd('\')
}
elseif ($ParentDir) {
    if (-not (Test-Path -LiteralPath $ParentDir)) { New-Item -ItemType Directory -Force -Path $ParentDir | Out-Null }
    $ProjectRoot = Join-Path (Resolve-Path -LiteralPath $ParentDir).Path $ProjectName
}
else { throw 'Pass -ProjectDir <project folder> or -ParentDir <folder for <ProjectName>>.' }

# a folder prepared by hand may already hold the git repo, the devops_ue submodule and
# project-local skills (devops_ue\skills\install_skills.bat project) - nothing else
$allowedExisting = @('.git', '.gitmodules', 'devops_ue', '.claude', '.agents', '.opencode')
$existingItems = @()
if (Test-Path -LiteralPath $ProjectRoot) { $existingItems = @(Get-ChildItem -LiteralPath $ProjectRoot -Force) }
$blocking = @($existingItems | Where-Object { $allowedExisting -notcontains $_.Name } | ForEach-Object { $_.Name })
if ($blocking.Count -gt 0) {
    throw "Target folder is not empty: $ProjectRoot (only .git, .gitmodules, devops_ue, .claude, .agents and .opencode may exist; found: $($blocking -join ', '))"
}
$existingDevops = Join-Path $ProjectRoot 'devops_ue'
$useExistingDevops = Test-Path -LiteralPath (Join-Path $existingDevops 'setup.bat')
if ((Test-Path -LiteralPath $existingDevops) -and -not $useExistingDevops) {
    throw "$existingDevops is empty: run 'git submodule update --init --recursive' in $ProjectRoot"
}

if (-not $DevopsSource) { $DevopsSource = Find-DevopsSource }
if (-not $DevopsSource -and $useExistingDevops) { $DevopsSource = $existingDevops }
if (-not $DevopsSource -or -not (Test-Path -LiteralPath (Join-Path $DevopsSource 'setup.bat'))) {
    throw 'devops_ue repository not found. Pass -DevopsSource <path to devops_ue>.'
}
$DevopsSource = (Resolve-Path -LiteralPath $DevopsSource).Path
$SkillRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
Test-SkillCopy $DevopsSource
# devops skills source (used by the OpenCode command sync below, before .claude\skills is copied)
$skillsSrc = Join-Path $DevopsSource 'skills'

# engine plugins with binaries of another engine build (Fab): headless editor runs (MainLevel, packaging) exit with code 1.
# Editor-only ones are switched off for those runs (and in config.bat for the bat scripts); a runtime one needs the engine fixed.
$staleAll = @(Get-StaleEnginePlugins -EnginePath $EnginePath)
$staleEditor = @($staleAll | Where-Object { $_.EditorOnly })
$disablePlugins = @($staleEditor | ForEach-Object Name)
if ($staleEditor) { Add-Warning (Get-StalePluginsNote $staleEditor) }
$staleRuntime = @($staleAll | Where-Object { -not $_.EditorOnly })
if ($staleRuntime) { Add-Warning "Engine plugin(s) $(($staleRuntime | ForEach-Object Name) -join ', ') have binaries of another engine build and runtime modules: cooking/packaging will fail. Fix: Epic Games Launcher > Library > engine > Verify (or update it)." }

$isEmpty = $Template -eq 'Empty'
if ($isEmpty) { $TemplateName = if ($Type -eq 'Cpp') { 'TP_Blank' } else { 'TP_BlankBP' } } else { $TemplateName = $Template }
$TemplateDir = Join-Path $EnginePath "Templates\$TemplateName"
if (-not (Test-Path -LiteralPath (Join-Path $TemplateDir "$TemplateName.uproject"))) {
    throw "Template not found: $TemplateDir. Install the engine templates: Epic Games Launcher > Unreal Engine > Library > engine version > Options > Templates and Feature Packs > Apply"
}
$templateHasSource = Test-Path -LiteralPath (Join-Path $TemplateDir 'Source')
if ($Type -eq 'Cpp' -and -not $templateHasSource) { throw "$TemplateName is a Blueprint template, pick its C++ version." }
if ($Type -eq 'Blueprint' -and $templateHasSource) { throw "$TemplateName is a C++ template, pick its Blueprint version." }

$variantInfo = $null
if ($Variant) {
    if ($isEmpty) { throw "-Variant needs an engine template (-Template TP_...), not Empty" }
    $variants = @(Get-TemplateVariants -TemplateDir $TemplateDir)
    $variantInfo = $variants | Where-Object { $_.Name -eq ($Variant -replace '^Variant_', '') } | Select-Object -First 1
    if (-not $variantInfo) {
        $have = if ($variants) { ($variants | ForEach-Object Name) -join ', ' } else { 'none: this template / engine has no variants' }
        throw "$TemplateName has no variant '$Variant' (available: $have)"
    }
}

$ClassPrefix = $ClassPrefix.Trim()
if ($ClassPrefix) {
    if ($Type -ne 'Cpp') { Add-Warning "-ClassPrefix is for C++ projects; ignored for a Blueprint project"; $ClassPrefix = '' }
    elseif ($ClassPrefix -cnotmatch '^[A-Z][A-Za-z0-9]{0,7}_?$') { throw "-ClassPrefix '$ClassPrefix': a letter first (upper case), then up to 7 letters/digits, an optional trailing '_' (STU, FB)" }
}
# A<GameMode>: the base game mode class without the A
$GameModeName = if ($ClassPrefix) { "${ClassPrefix}GameMode" } else { "${ProjectName}GameMode" }

$Copyright = $Copyright.Trim() -replace '^//\s*', ''
$CopyrightLine = "// $Copyright"
$ApiMacro = "$($ProjectName.ToUpperInvariant())_API"
$UProjectPath = Join-Path $ProjectRoot "$ProjectName.uproject"

Write-Host "Project : $ProjectRoot ($Type)"
Write-Host "Engine  : $EnginePath ($($engineInfo.Version), association '$EngineAssociation')"
Write-Host "Template: $TemplateName$(if ($isEmpty) { ' + empty MainLevel' })$(if ($variantInfo) { ", variant $($variantInfo.Name)" })"
if ($Type -eq 'Cpp') { Write-Host "Classes : $(if ($ClassPrefix) { "prefix $ClassPrefix (A${GameModeName})" } else { "no prefix (A${GameModeName})" })" }
Write-Host "Devops  : $DevopsSource ($DevopsMode)"

# ---------------------------------------------------------------------------------------------
Write-Step "Copying template $TemplateName"

$foldersToIgnore = New-Object System.Collections.Generic.List[string]
$filesToIgnore = New-Object System.Collections.Generic.List[string]
$sharedPacks = New-Object System.Collections.Generic.List[object]
foreach ($f in 'Binaries', 'Build', 'Intermediate', 'Saved', 'Media', 'DerivedDataCache') { $foldersToIgnore.Add($f) }
foreach ($f in "$TemplateName.uproject", "$TemplateName.png", 'Config/TemplateDefs.ini', 'Config/config.ini', 'Manifest.json', 'contents.txt') { $filesToIgnore.Add($f) }

$defsPath = Join-Path $TemplateDir 'Config\TemplateDefs.ini'
if (Test-Path -LiteralPath $defsPath) {
    foreach ($line in [IO.File]::ReadAllLines($defsPath)) {
        $l = $line.Trim()
        if ($l -match '^FoldersToIgnore=(.+)$') { $foldersToIgnore.Add($Matches[1].Trim('"').Replace('%TEMPLATENAME%', $TemplateName).Replace('\', '/')) }
        elseif ($l -match '^FilesToIgnore=(.+)$') { $filesToIgnore.Add($Matches[1].Trim('"').Replace('%TEMPLATENAME%', $TemplateName).Replace('\', '/')) }
        elseif ($l -match '^SharedContentPacks=\(MountName="([^"]+)",DetailLevels=\(([^)]*)\)\)') {
            $levels = @($Matches[2] -split ',' | ForEach-Object { $_.Trim().Trim('"') } | Where-Object { $_ })
            $sharedPacks.Add([pscustomobject]@{ Mount = $Matches[1]; Levels = $levels })
        }
    }
    $syncOpenCode = Join-Path $skillsSrc 'sync_opencode_commands.ps1'
    if ((Test-Path -LiteralPath $syncOpenCode) -and ((Test-Path -LiteralPath (Join-Path $ProjectRoot '.opencode')) -or (Test-Path -LiteralPath (Join-Path $ProjectRoot '.agents')))) {
        & powershell -NoProfile -ExecutionPolicy Bypass -File $syncOpenCode -SkillsSrc $skillsSrc -CommandsDir (Join-Path $ProjectRoot '.opencode\commands') -SkillPathPrefix '.agents/skills'
    }
}
# Blueprint template variant: its packs (TemplateResources\...\Variant_X) are copied like the shared packs, into /Game/Variant_X
if ($variantInfo) {
    foreach ($pack in @($variantInfo.Packs)) {
        if (-not ($sharedPacks | Where-Object { $_.Mount -eq $pack.Mount })) { $sharedPacks.Add($pack) }
    }
}

$textExtensions = @('.cpp', '.h', '.ini', '.cs')
$templateDirFull = (Resolve-Path -LiteralPath $TemplateDir).Path.TrimEnd('\')
foreach ($file in Get-ChildItem -LiteralPath $TemplateDir -Recurse -File -Force) {
    $rel = $file.FullName.Substring($templateDirFull.Length + 1).Replace('\', '/')
    $skip = $false
    foreach ($folder in $foldersToIgnore) { if ($rel.StartsWith("$folder/", [StringComparison]::OrdinalIgnoreCase)) { $skip = $true; break } }
    if (-not $skip) { foreach ($ign in $filesToIgnore) { if ($rel -ieq $ign) { $skip = $true; break } } }
    if ($skip) { continue }

    $ext = $file.Extension.ToLowerInvariant()
    # class prefix: C++ sources and config (class names), not the .cs target rules (TP_ThirdPersonEditorTarget stays <Project>EditorTarget)
    $classFile = $ext -in '.h', '.cpp', '.ini'
    $destRel = $rel
    if ($rel.StartsWith('Source/', [StringComparison]::OrdinalIgnoreCase)) {
        $dirPart = Split-Path -Parent $rel
        $leaf = Split-Path -Leaf $rel
        if ($classFile) { $leaf = Replace-TemplateClassNames $leaf $TemplateName $ClassPrefix }
        $destRel = Replace-TemplateName "$dirPart/$leaf" $TemplateName $ProjectName
    }
    elseif ($textExtensions -contains $ext) {
        $dirPart = Split-Path -Parent $rel
        $namePart = Replace-TemplateName (Split-Path -Leaf $rel) $TemplateName $ProjectName
        $destRel = if ($dirPart) { "$dirPart/$namePart" } else { $namePart }
    }
    $dest = Join-Path $ProjectRoot ($destRel.Replace('/', '\'))

    if ($textExtensions -contains $ext) {
        $text = Read-Text $file.FullName
        if ($classFile) { $text = Replace-TemplateClassNames $text $TemplateName $ClassPrefix }
        Write-Text $dest (Replace-TemplateName $text $TemplateName $ProjectName)
    }
    else {
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dest) | Out-Null
        Copy-Item -LiteralPath $file.FullName -Destination $dest -Force
    }
}

# shared content packs (LevelPrototyping, Characters, Input, ...) are mounted into /Game/<MountName>
foreach ($pack in $sharedPacks) {
    $resources = Join-Path $EnginePath 'Templates\TemplateResources'
    $packDir = $null
    foreach ($level in @($pack.Levels) + @('High', 'Standard')) {
        $candidate = Join-Path $resources "$level\$($pack.Mount)"
        if (Test-Path -LiteralPath (Join-Path $candidate 'Content')) { $packDir = $candidate; break }
    }
    if (-not $packDir) { Add-Warning "Shared content pack '$($pack.Mount)' not found in $resources"; continue }
    Write-Host "  shared pack $($pack.Mount) <- $packDir"
    $destContent = Join-Path $ProjectRoot "Content\$($pack.Mount)"
    New-Item -ItemType Directory -Force -Path $destContent | Out-Null
    Get-ChildItem -LiteralPath (Join-Path $packDir 'Content') -Force | Where-Object { $_.Name -ne 'manifest.json' } |
        ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination $destContent -Recurse -Force }
    foreach ($external in '__ExternalActors__', '__ExternalObjects__') {
        $src = Join-Path $packDir $external
        if (Test-Path -LiteralPath $src) {
            $dst = Join-Path $ProjectRoot "Content\$external\$($pack.Mount)"
            New-Item -ItemType Directory -Force -Path $dst | Out-Null
            Get-ChildItem -LiteralPath $src -Force | ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination $dst -Recurse -Force }
        }
    }
    $syncOpenCode = Join-Path $skillsSrc 'sync_opencode_commands.ps1'
    if ((Test-Path -LiteralPath $syncOpenCode) -and ((Test-Path -LiteralPath (Join-Path $ProjectRoot '.opencode')) -or (Test-Path -LiteralPath (Join-Path $ProjectRoot '.agents')))) {
        & powershell -NoProfile -ExecutionPolicy Bypass -File $syncOpenCode -SkillsSrc $skillsSrc -CommandsDir (Join-Path $ProjectRoot '.opencode\commands') -SkillPathPrefix '.agents/skills'
    }
}

# ---------------------------------------------------------------------------------------------
Write-Step 'Writing .uproject'

$uprojectText = Replace-TemplateName (Read-Text (Join-Path $TemplateDir "$TemplateName.uproject")) $TemplateName $ProjectName
$uprojectText = [regex]::Replace($uprojectText, '"EngineAssociation"\s*:\s*"[^"]*"', "`"EngineAssociation`": `"$EngineAssociation`"")
Write-Text $UProjectPath $uprojectText

# ---------------------------------------------------------------------------------------------
Write-Step 'Configuring Config/*.ini'

$defaultGame = Join-Path $ProjectRoot 'Config\DefaultGame.ini'
$defaultEngine = Join-Path $ProjectRoot 'Config\DefaultEngine.ini'
if (-not (Test-Path -LiteralPath $defaultGame)) { Write-Text $defaultGame '' }
if (-not (Test-Path -LiteralPath $defaultEngine)) { Write-Text $defaultEngine '' }

$general = '/Script/EngineSettings.GeneralProjectSettings'
Set-IniValue $defaultGame $general 'ProjectID' ([guid]::NewGuid().ToString('N').ToUpperInvariant())
Set-IniValue $defaultGame $general 'ProjectName' $ProjectName
Set-IniValue $defaultGame $general 'CopyrightNotice' $Copyright
if ($CompanyName) { Set-IniValue $defaultGame $general 'CompanyName' $CompanyName }

$maps = '/Script/EngineSettings.GameMapsSettings'
if ($isEmpty) {
    $mainMap = '/Game/Maps/MainLevel'
    Set-IniValue $defaultEngine $maps 'GameDefaultMap' "$mainMap.MainLevel"
    Set-IniValue $defaultEngine $maps 'EditorStartupMap' "$mainMap.MainLevel"
}
else {
    if ($variantInfo -and -not $variantInfo.Map) {
        # Blueprint "All": every variant pack is copied, the template's own level stays the start map
        Write-Host "  variant $($variantInfo.Name): packs $($variantInfo.Folder), start map stays the template's"
    }
    elseif ($variantInfo) {
        # what the editor's "Variants" dropdown does: start map and game mode of the chosen genre
        $mapObject = "$($variantInfo.Map).$(($variantInfo.Map -split '/')[-1])"
        Set-IniValue $defaultEngine $maps 'GameDefaultMap' $mapObject
        Set-IniValue $defaultEngine $maps 'EditorStartupMap' $mapObject
        if ($variantInfo.GameMode) { Set-IniValue $defaultEngine $maps 'GlobalDefaultGameMode' $variantInfo.GameMode }
        else { Write-Host "  variant $($variantInfo.Name) has no game mode blueprint: the game mode comes from the level" }
        Write-Host "  variant $($variantInfo.Name): start map $mapObject"
    }
    $gameMap = Get-IniValue $defaultEngine 'GameDefaultMap'
    $mainMap = if ($gameMap -like '/Game/*') { $gameMap -replace '\.[^./]+$', '' } else { '' }
}
if ($mainMap) { Add-IniLine $defaultGame '/Script/UnrealEd.ProjectPackagingSettings' "+MapsToCook=(FilePath=`"$mainMap`")" }

if ($Type -eq 'Cpp') {
    if ($isEmpty) { Set-IniValue $defaultEngine $maps 'GlobalDefaultGameMode' "/Script/$ProjectName.$GameModeName" }

    # Template assets reference /Script/<TemplateName> classes - redirect them to the new module (same as the editor's New Project wizard).
    if (-not $isEmpty) {
        $engineSection = '/Script/Engine.Engine'
        Add-IniLine $defaultEngine $engineSection "+ActiveGameNameRedirects=(OldGameName=`"$TemplateName`",NewGameName=`"/Script/$ProjectName`")"
        Add-IniLine $defaultEngine $engineSection "+ActiveGameNameRedirects=(OldGameName=`"/Script/$TemplateName`",NewGameName=`"/Script/$ProjectName`")"
        $templateHeaders = Get-ChildItem -LiteralPath (Join-Path $TemplateDir 'Source') -Recurse -Filter '*.h' -File
        foreach ($h in $templateHeaders) {
            foreach ($m in [regex]::Matches((Read-Text $h.FullName), '(?:UCLASS|USTRUCT|UENUM|UINTERFACE)\s*\([^)]*\)\s*(?:class|struct|enum(?:\s+class)?)\s+(?:\w+_API\s+)?([AUFIE]?)(\w+)')) {
                $oldName = $m.Groups[2].Value
                if ($oldName -notmatch [regex]::Escape($TemplateName)) { continue }
                $newName = Replace-TemplateName (Replace-TemplateClassNames $oldName $TemplateName $ClassPrefix) $TemplateName $ProjectName
                Add-IniLine $defaultEngine $engineSection "+ActiveClassRedirects=(OldClassName=`"$oldName`",NewClassName=`"$newName`")"
            }
        }
    }
    $syncOpenCode = Join-Path $skillsSrc 'sync_opencode_commands.ps1'
    if ((Test-Path -LiteralPath $syncOpenCode) -and ((Test-Path -LiteralPath (Join-Path $ProjectRoot '.opencode')) -or (Test-Path -LiteralPath (Join-Path $ProjectRoot '.agents')))) {
        & powershell -NoProfile -ExecutionPolicy Bypass -File $syncOpenCode -SkillsSrc $skillsSrc -CommandsDir (Join-Path $ProjectRoot '.opencode\commands') -SkillPathPrefix '.agents/skills'
    }
}

# ---------------------------------------------------------------------------------------------
if ($Type -eq 'Cpp' -and $StripComments -and -not $isEmpty) {
    Write-Step 'Removing obvious template comments'
    & (Join-Path $PSScriptRoot 'strip_comments.ps1') -Path (Join-Path $ProjectRoot 'Source') -Show 0
}

if ($Type -eq 'Cpp') {
    Write-Step "Creating A${GameModeName} and copyright headers"

    $moduleDir = Join-Path $ProjectRoot "Source\$ProjectName"
    $existingGameMode = Get-ChildItem -LiteralPath (Join-Path $ProjectRoot 'Source') -Recurse -Filter '*.h' -File |
        Where-Object { (Read-Text $_.FullName) -match "class\s+(?:\w+_API\s+)?A${GameModeName}\b" } | Select-Object -First 1
    if ($existingGameMode) {
        Write-Host "  A${GameModeName} already exists in template: $($existingGameMode.FullName)"
    }
    else {
        foreach ($pair in @(@('GameMode.h.template', "${GameModeName}.h"), @('GameMode.cpp.template', "${GameModeName}.cpp"))) {
            $text = Read-Text (Join-Path $SkillRoot "templates\$($pair[0])")
            $text = $text.Replace('{{COPYRIGHT_LINE}}', $CopyrightLine).Replace('{{GAME_MODE}}', $GameModeName).Replace('{{PROJECT_NAME}}', $ProjectName).Replace('{{API_MACRO}}', $ApiMacro)
            Write-Text (Join-Path $moduleDir $pair[1]) $text
            Write-Host "  created Source\$ProjectName\$($pair[1])"
        }
    }

    foreach ($src in Get-ChildItem -LiteralPath (Join-Path $ProjectRoot 'Source') -Recurse -File -Include '*.h', '*.cpp', '*.cs') {
        $text = Read-Text $src.FullName
        $text = $text.TrimStart([char]0xFEFF)
        if ($text -match '^\s*//[^\r\n]*Copyright[^\r\n]*') {
            $text = [regex]::Replace($text, '^\s*//[^\r\n]*Copyright[^\r\n]*', $CopyrightLine.Replace('$', '$$'))
        }
        else {
            $text = "$CopyrightLine`r`n`r`n$text"
        }
        Write-Text $src.FullName $text
    }
}

# ---------------------------------------------------------------------------------------------
Write-Step 'Git repository and devops_ue'

$git = Get-Command git -ErrorAction SilentlyContinue
Push-Location $ProjectRoot
try {
    if ($git -and -not (Test-Path -LiteralPath (Join-Path $ProjectRoot '.git'))) { git init --quiet | Out-Null }
    elseif ($git) { Write-Host '  using the existing git repository' }
    $devopsDest = Join-Path $ProjectRoot 'devops_ue'
    $addedAsSubmodule = $false
    if ($useExistingDevops) {
        $addedAsSubmodule = $true  # keep what the user added (submodule or copy)
        Write-Host '  using the existing devops_ue'
    }
    elseif ($DevopsMode -eq 'Submodule' -and $git) {
        if (-not $DevopsUrl) { try { $DevopsUrl = (git -C $DevopsSource config --get remote.origin.url) } catch { $DevopsUrl = '' } }
        if ($DevopsUrl) {
            git submodule add $DevopsUrl devops_ue
            if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath (Join-Path $devopsDest 'setup.bat'))) { $addedAsSubmodule = $true }
            else { Add-Warning "git submodule add $DevopsUrl failed, falling back to copying $DevopsSource" }
        }
        else { Add-Warning 'devops_ue remote url is unknown, copying the local repository instead of adding a submodule' }
    }
    if (-not $addedAsSubmodule) {
        if (Test-Path -LiteralPath $devopsDest) { Remove-Item -LiteralPath $devopsDest -Recurse -Force }
        robocopy $DevopsSource $devopsDest /E /XD .git /XF .git /NFL /NDL /NJH /NJS /NP | Out-Null
        if ($LASTEXITCODE -ge 8) { throw "robocopy failed with code $LASTEXITCODE" }
    }
}
finally { Pop-Location }

# ---------------------------------------------------------------------------------------------
Write-Step 'Running devops_ue\setup.bat'

$code = Invoke-Bat (Join-Path $ProjectRoot 'devops_ue\setup.bat')
$devopsData = Join-Path $ProjectRoot 'devops_data'
$configBat = Join-Path $devopsData 'config.bat'
if (-not (Test-Path -LiteralPath $configBat)) { throw "setup.bat failed (code $code): $configBat was not created" }

$config = Read-Text $configBat
# [^\r\n]* - keep CRLF line endings, cmd.exe misparses LF-only lines
$config = [regex]::Replace($config, '(?m)^set EnginePath=[^\r\n]*', ("set EnginePath=$EnginePath").Replace('$', '$$'))
$config = [regex]::Replace($config, '(?m)^set COPYRIGHT_LINE=[^\r\n]*', ("set COPYRIGHT_LINE=$CopyrightLine").Replace('$', '$$'))
# older config.template: unquoted '<' is parsed as a redirection even when the condition is false
$config = $config.Replace('set ProjectPureName=<ProjectName>', 'set "ProjectPureName=<ProjectName>"')
if ($disablePlugins) {
    # the bat scripts (package_game.bat, cook_*.bat, run_tests.bat, package_wasm.bat) pass these to the cooker / editor
    $value = $disablePlugins -join ','
    if ($config -match '(?m)^set DisablePlugins=') { $config = [regex]::Replace($config, '(?m)^set DisablePlugins=[^\r\n]*', "set DisablePlugins=$value") }
    else {
        # config.bat from an older template: the variable and the derived arguments at the end
        $config = $config.TrimEnd() + "`r`n`r`nrem Engine plugins switched off in headless editor runs (binaries of another engine build); remove once the engine is fixed`r`n" +
            "set DisablePlugins=$value`r`nset `"DisablePluginsArg=-DisablePlugins=%DisablePlugins%`"`r`nset CookerPluginsArg=-AdditionalCookerOptions=`"-DisablePlugins=%DisablePlugins%`"`r`n"
    }
    Write-Host "  config.bat: DisablePlugins=$value"
}
Write-Text $configBat $config

# ---------------------------------------------------------------------------------------------
Write-Step 'Copying root files, skills and AGENTS.md'

$rootFiles = @('.clang-format', '.gitignore', 'LICENSE.md', 'generate_project_files.bat', 'clean_intermediate_files.bat', 'package_game.bat')
if ($Type -eq 'Cpp') { $rootFiles += @('format_all_files.bat', 'run_tests.bat') }
$templateNames = @{ '.clang-format' = '.clang-format'; '.gitignore' = '.gitignore'; 'LICENSE.md' = 'LICENSE' }
foreach ($f in $rootFiles) {
    # prefer templates of the local devops_ue (may be newer than the submodule revision)
    $tplName = if ($templateNames.ContainsKey($f)) { $templateNames[$f] } else { [IO.Path]::GetFileNameWithoutExtension($f) }
    $src = Join-Path $DevopsSource "setup\$tplName.template"
    if (-not (Test-Path -LiteralPath $src)) { $src = Join-Path $devopsData $f }
    if (Test-Path -LiteralPath $src) { Copy-Item -LiteralPath $src -Destination (Join-Path $ProjectRoot $f) -Force; Write-Host "  $f" }
    else { Add-Warning "$src not found" }
}
$gitignore = Join-Path $ProjectRoot '.gitignore'
$gitignoreText = Read-Text $gitignore
foreach ($entry in '*.slnx', '.idea/', '*.code-workspace') { if ($gitignoreText -notmatch [regex]::Escape($entry)) { $gitignoreText = $gitignoreText.TrimEnd() + "`r`n$entry`r`n" } }
Write-Text $gitignore $gitignoreText
Write-Text (Join-Path $ProjectRoot 'README.md') "# $ProjectName`r`n"

# devops skills -> .claude/skills
# .claude\skills always; .agents\skills (Codex / OpenCode / Antigravity) too when the folder is already there
# (install_skills.bat project codex|opencode|antigravity|all was run in this folder)
$skillsDsts = @('.claude\skills')
if (Test-Path -LiteralPath (Join-Path $ProjectRoot '.agents')) { $skillsDsts += '.agents\skills' }
if (Test-Path -LiteralPath $skillsSrc) {
    foreach ($rel in $skillsDsts) {
        $skillsDst = Join-Path $ProjectRoot $rel
        foreach ($skill in Get-ChildItem -LiteralPath $skillsSrc -Directory) {
            if (-not (Test-Path -LiteralPath (Join-Path $skill.FullName 'SKILL.md'))) { continue }
            New-Item -ItemType Directory -Force -Path $skillsDst | Out-Null
            Copy-Item -LiteralPath $skill.FullName -Destination $skillsDst -Recurse -Force
            Remove-Item -LiteralPath (Join-Path $skillsDst "$($skill.Name)\devops_source.txt") -Force -ErrorAction SilentlyContinue
            Write-Host "  $rel\$($skill.Name)"
        }
    }
    $syncOpenCode = Join-Path $skillsSrc 'sync_opencode_commands.ps1'
    if ((Test-Path -LiteralPath $syncOpenCode) -and ((Test-Path -LiteralPath (Join-Path $ProjectRoot '.opencode')) -or (Test-Path -LiteralPath (Join-Path $ProjectRoot '.agents')))) {
        & powershell -NoProfile -ExecutionPolicy Bypass -File $syncOpenCode -SkillsSrc $skillsSrc -CommandsDir (Join-Path $ProjectRoot '.opencode\commands') -SkillPathPrefix '.agents/skills'
    }
}

# AGENTS.md (+ CLAUDE.md that imports it for Claude Code)
$agentsTemplate = Join-Path $DevopsSource 'setup\AGENTS.md.template'
if (Test-Path -LiteralPath $agentsTemplate) {
    $projectTypeText = if ($Type -eq 'Cpp') { 'C++' } else { 'Blueprint' }
    $agents = (Read-Text $agentsTemplate).Replace('{{PROJECT_NAME}}', $ProjectName).Replace('{{PROJECT_TYPE}}', $projectTypeText).
        Replace('{{ENGINE_VERSION}}', $engineInfo.MajorMinor).Replace('{{COPYRIGHT_LINE}}', $CopyrightLine).
        Replace('{{MAIN_MAP}}', $(if ($mainMap) { $mainMap } else { '-' })).Replace('{{GAME_MODE}}', $GameModeName)
    # class prefix rule for new classes; the placeholder line goes away without a prefix (and for Blueprint projects)
    $prefixRule = if ($ClassPrefix) {
        "* Class prefix ``$ClassPrefix``: every new project class/struct/enum gets it after the Unreal letter - ``A${ClassPrefix}BaseCharacter``, " +
        "``U${ClassPrefix}HealthComponent``, ``F${ClassPrefix}AmmoData``, ``E${ClassPrefix}WeaponState`` (files ``${ClassPrefix}BaseCharacter.h/.cpp``)."
    } else { '' }
    $agents = if ($prefixRule) { $agents.Replace('{{CLASS_PREFIX_RULE}}', $prefixRule) } else { [regex]::Replace($agents, '(?m)^\{\{CLASS_PREFIX_RULE\}\}\r?\n', '') }
    Write-Text (Join-Path $ProjectRoot 'AGENTS.md') $agents
    Write-Text (Join-Path $ProjectRoot 'CLAUDE.md') "@AGENTS.md`r`n"
    Write-Host '  AGENTS.md, CLAUDE.md'
}
else { Add-Warning "$agentsTemplate not found, AGENTS.md was not created" }

# ---------------------------------------------------------------------------------------------
# Engine registration for unregistered builds (writes the GUID association into the .uproject)
if (-not $EngineAssociation) {
    $vs = 'C:\Program Files (x86)\Epic Games\Launcher\Engine\Binaries\Win64\UnrealVersionSelector.exe'
    if (-not (Test-Path -LiteralPath $vs)) { $vs = Join-Path $env:LOCALAPPDATA 'Epic Games\Launcher\Engine\Binaries\Win64\UnrealVersionSelector.exe' }
    if (Test-Path -LiteralPath $vs) {
        Write-Step 'Registering engine for the project (UnrealVersionSelector)'
        & $vs -switchversionsilent $UProjectPath $EnginePath | Out-Null
    }
    else { Add-Warning 'EngineAssociation is empty and UnrealVersionSelector was not found: open the .uproject once and pick the engine.' }
}

# ---------------------------------------------------------------------------------------------
$editorReady = $true
if ($Type -eq 'Cpp') {
    Write-Step 'Generating project files'
    $code = Invoke-Bat (Join-Path $ProjectRoot 'generate_project_files.bat')
    if ($code -ne 0) { Add-Warning "generate_project_files.bat exited with code $code" }

    if (Get-Command clang-format -ErrorAction SilentlyContinue) {
        Write-Step 'Formatting sources with .clang-format'
        Invoke-Bat (Join-Path $ProjectRoot 'format_all_files.bat') | Out-Null
    }
    else { Add-Warning 'clang-format not found in PATH, sources were not formatted' }

    if (-not $SkipBuild) {
        Write-Step "Building ${ProjectName}Editor Win64 Development"
        $buildBat = Join-Path $EnginePath 'Engine\Build\BatchFiles\Build.bat'
        $code = Invoke-Bat $buildBat "${ProjectName}Editor Win64 Development -Project=`"$UProjectPath`" -WaitMutex"
        if ($code -ne 0) { $editorReady = $false; Add-Warning "Editor build failed (code $code)" }
    }
    else { $editorReady = $false }
}

# ---------------------------------------------------------------------------------------------
if ($isEmpty -and -not $SkipMainLevel) {
    $mapFile = Join-Path $ProjectRoot 'Content\Maps\MainLevel.umap'
    if (-not $editorReady) {
        Add-Warning 'Editor binaries are not built, MainLevel was not created. Create /Game/Maps/MainLevel in the editor (File > New Level > Empty Level).'
    }
    else {
        Write-Step 'Creating empty /Game/Maps/MainLevel (editor commandlet, may take a while on first launch)'
        $editorCmd = Join-Path $EnginePath 'Engine\Binaries\Win64\UnrealEditor-Cmd.exe'
        $pyScript = Join-Path $PSScriptRoot 'create_main_level.py'
        $env:UE_NEW_LEVEL_PATH = '/Game/Maps/MainLevel'
        $editorArgs = "`"$UProjectPath`" -run=pythonscript -script=`"$pyScript`" -EnablePlugins=PythonScriptPlugin " +
            '-unattended -nopause -nosplash -nullrhi -nosound -nop4' + $(if ($disablePlugins) { " -DisablePlugins=$($disablePlugins -join ',')" })
        Invoke-Exe $editorCmd $editorArgs | Out-Null

        if (-not (Test-Path -LiteralPath $mapFile)) {
            # fallback: enable the Python plugin in the .uproject for one run
            Write-Host '  retrying with PythonScriptPlugin enabled in the .uproject'
            $backup = Read-Text $UProjectPath
            $u = $backup | ConvertFrom-Json
            $plugins = @(); if ($u.PSObject.Properties['Plugins']) { $plugins = @($u.Plugins) }
            $plugins += [pscustomobject]@{ Name = 'PythonScriptPlugin'; Enabled = $true }
            $u | Add-Member -NotePropertyName Plugins -NotePropertyValue $plugins -Force
            Write-Text $UProjectPath ($u | ConvertTo-Json -Depth 10)
            try { Invoke-Exe $editorCmd $editorArgs | Out-Null } finally { Write-Text $UProjectPath $backup }
        }
        Remove-Item Env:\UE_NEW_LEVEL_PATH -ErrorAction SilentlyContinue

        if (Test-Path -LiteralPath $mapFile) { Write-Host "  created $mapFile" }
        else { Add-Warning "MainLevel was not created, see $ProjectRoot\Saved\Logs. Create /Game/Maps/MainLevel in the editor." }
    }
}

# ---------------------------------------------------------------------------------------------
if ($Package) {
    Write-Step 'Packaging (package_game.bat)'
    $code = Invoke-Bat (Join-Path $ProjectRoot 'package_game.bat')
    if ($code -ne 0) { Add-Warning "Packaging failed (code $code)" } else { Write-Host "  build: $ProjectRoot\Build" }
}

# ---------------------------------------------------------------------------------------------
Write-FinalStep 'Done'
Write-Host "Project: $UProjectPath"
if ($Warnings.Count -gt 0) {
    Write-Host 'Warnings:' -ForegroundColor Yellow
    foreach ($w in $Warnings) { Write-Host "  - $w" -ForegroundColor Yellow }
}

Write-Timing
