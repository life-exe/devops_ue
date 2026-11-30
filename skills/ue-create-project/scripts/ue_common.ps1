# Copyright LifeEXE. All Rights Reserved.
# Shared helpers for ue-create-project scripts (dot-source this file).

function Get-UnrealEngineInfo {
    param([string]$Path, [string]$Association = '', [string]$Source = '')

    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    $Path = $Path.Trim().TrimEnd('\', '/')
    $buildVersion = Join-Path $Path 'Engine\Build\Build.version'
    if (-not (Test-Path -LiteralPath $buildVersion)) { return $null }

    try { $json = [IO.File]::ReadAllText($buildVersion) | ConvertFrom-Json } catch { return $null }
    if ([int]$json.MajorVersion -lt 5) { return $null }

    $installed = Test-Path -LiteralPath (Join-Path $Path 'Engine\Build\InstalledBuild.txt')
    [pscustomobject]@{
        Version     = "$($json.MajorVersion).$($json.MinorVersion).$($json.PatchVersion)"
        MajorMinor  = "$($json.MajorVersion).$($json.MinorVersion)"
        Path        = (Resolve-Path -LiteralPath $Path).Path
        Association = $Association
        Installed   = $installed
        EditorBuilt = Test-Path -LiteralPath (Join-Path $Path 'Engine\Binaries\Win64\UnrealEditor.exe')
        Source      = $Source
    }
}

# Engine plugins whose binaries are of another engine build (their UnrealEditor.modules BuildId differs from the engine's).
# The editor skips their modules, and a headless run (-unattended: cook, packaging, tests, commandlets) exits with code 1:
# "Plugin 'Fab' failed to load because module 'Fab' could not be found". Seen with Fab updated by the Launcher apart from
# the engine (UE 5.9.0). Bridge is excluded: the engine loads it whatever its BuildId (ModuleManager::IsManifestFromCurrentBuild).
# Quick (default, ~0.2 s): Engine\Plugins\<Name> and Engine\Plugins\Marketplace\<Name>, where separately updated plugins live.
# -Full (~6 s): every plugin. Returns Name, BuildId, EngineBuildId, Dir, EditorOnly (all modules editor/uncooked-only:
# disabling the plugin changes no game build).
function Get-StaleEnginePlugins {
    param([Parameter(Mandatory)][string]$EnginePath, [switch]$Full)
    $engineManifest = Join-Path $EnginePath 'Engine\Binaries\Win64\UnrealEditor.modules'
    if (-not (Test-Path -LiteralPath $engineManifest)) { return }
    $getId = { param($f) ([regex]::Match([IO.File]::ReadAllText($f), '"BuildId"\s*:\s*"([^"]*)"')).Groups[1].Value }
    $engineId = & $getId $engineManifest
    $pluginsDir = Join-Path $EnginePath 'Engine\Plugins'
    if (-not $engineId -or -not (Test-Path -LiteralPath $pluginsDir)) { return }
    if ($Full) { $manifests = [IO.Directory]::EnumerateFiles($pluginsDir, 'UnrealEditor.modules', [IO.SearchOption]::AllDirectories) }
    else {
        $dirs = @(Get-ChildItem -LiteralPath $pluginsDir -Directory -ErrorAction SilentlyContinue)
        $market = Join-Path $pluginsDir 'Marketplace'
        if (Test-Path -LiteralPath $market) { $dirs += @(Get-ChildItem -LiteralPath $market -Directory -ErrorAction SilentlyContinue) }
        $manifests = @($dirs | ForEach-Object { Join-Path $_.FullName 'Binaries\Win64\UnrealEditor.modules' } | Where-Object { Test-Path -LiteralPath $_ })
    }
    $editorTypes = 'Editor', 'EditorNoCommandlet', 'EditorAndProgram', 'UncookedOnly', 'DeveloperTool', 'Program'
    foreach ($m in $manifests) {
        if ($m -like '*\Engine\Plugins\Bridge\*') { continue }
        $id = & $getId $m
        if (-not $id -or $id -eq $engineId) { continue }
        $dir = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $m))   # <plugin>\Binaries\Win64\UnrealEditor.modules
        $uplugin = Get-ChildItem -LiteralPath $dir -Filter '*.uplugin' -File -ErrorAction SilentlyContinue | Select-Object -First 1
        $editorOnly = $false
        if ($uplugin) {
            try {
                $types = @((Get-Content -LiteralPath $uplugin.FullName -Raw | ConvertFrom-Json).Modules | ForEach-Object { $_.Type })
                $editorOnly = $types.Count -gt 0 -and -not ($types | Where-Object { $_ -notin $editorTypes })
            }
            catch { }
        }
        [pscustomobject]@{
            Name          = $(if ($uplugin) { $uplugin.BaseName } else { Split-Path -Leaf $dir })
            BuildId       = $id
            EngineBuildId = $engineId
            Dir           = $dir
            EditorOnly    = $editorOnly
        }
    }
}

# For a headless editor run (cook, packaging, tests, commandlets): the stale plugins to pass as -DisablePlugins=<names>
# (quick check). Throws when one has runtime modules - disabling it would change the game build, the engine must be fixed.
function Get-HeadlessStalePlugins {
    param([Parameter(Mandatory)][string]$EnginePath)
    $stale = @(Get-StaleEnginePlugins -EnginePath $EnginePath)
    $runtime = @($stale | Where-Object { -not $_.EditorOnly })
    if ($runtime) {
        throw "Engine plugin(s) $(($runtime | ForEach-Object { "$($_.Name) (BuildId $($_.BuildId) != engine $($_.EngineBuildId))" }) -join ', ') have binaries of another engine build and runtime modules: the editor skips them and disabling them would change the game. Fix the engine: Epic Games Launcher > Library > engine > Verify (or update it)."
    }
    return $stale
}
function Get-StalePluginsNote($Stale) {
    "Engine plugin(s) $(($Stale | ForEach-Object { "$($_.Name) (BuildId $($_.BuildId) != engine $($_.EngineBuildId))" }) -join ', ') have binaries of another engine build (headless editor runs exit with code 1): this run disables them (-DisablePlugins=$(($Stale | ForEach-Object Name) -join ',')). Fix: Epic Games Launcher > Library > engine > Verify (or update it)."
}

function Get-UnrealEngines {
    $found = New-Object System.Collections.ArrayList

    # 1. Epic Games Launcher installs (registry)
    foreach ($root in 'HKLM:\SOFTWARE\EpicGames\Unreal Engine', 'HKLM:\SOFTWARE\WOW6432Node\EpicGames\Unreal Engine') {
        if (-not (Test-Path $root)) { continue }
        foreach ($key in Get-ChildItem $root -ErrorAction SilentlyContinue) {
            $dir = (Get-ItemProperty $key.PSPath -ErrorAction SilentlyContinue).InstalledDirectory
            $info = Get-UnrealEngineInfo -Path $dir -Association $key.PSChildName -Source 'Launcher'
            if ($info) { [void]$found.Add($info) }
        }
    }

    # 2. Epic Games Launcher manifest
    $launcherDat = Join-Path $env:ProgramData 'Epic\UnrealEngineLauncher\LauncherInstalled.dat'
    if (Test-Path -LiteralPath $launcherDat) {
        try {
            $dat = [IO.File]::ReadAllText($launcherDat) | ConvertFrom-Json
            foreach ($item in $dat.InstallationList) {
                if ($item.AppName -notmatch '^UE_(\d+\.\d+)') { continue }
                $info = Get-UnrealEngineInfo -Path $item.InstallLocation -Association $Matches[1] -Source 'Launcher'
                if ($info) { [void]$found.Add($info) }
            }
        } catch { }
    }

    # 3. Source / custom builds registered by UnrealVersionSelector
    $builds = 'HKCU:\Software\Epic Games\Unreal Engine\Builds'
    if (Test-Path $builds) {
        $props = Get-ItemProperty $builds
        foreach ($p in $props.PSObject.Properties) {
            if ($p.Name -like 'PS*') { continue }
            $info = Get-UnrealEngineInfo -Path $p.Value -Association $p.Name -Source 'Registered build'
            if ($info) { [void]$found.Add($info) }
        }
    }

    # 4. Well-known folders on every local drive
    $drives = Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue | Where-Object { $_.Root -match '^[A-Z]:\\$' }
    foreach ($d in $drives) {
        foreach ($pattern in 'Program Files\Epic Games\UE_*', 'Epic Games\UE_*', 'EpicGames\UE_*', 'UE_*', 'UnrealEngine*', 'Unreal\UE_*', 'Unreal\UnrealEngine*') {
            foreach ($dir in Get-ChildItem -Path (Join-Path $d.Root $pattern) -Directory -ErrorAction SilentlyContinue) {
                $assoc = ''
                $isInstalled = Test-Path -LiteralPath (Join-Path $dir.FullName 'Engine\Build\InstalledBuild.txt')
                if ($isInstalled -and $dir.Name -match '^UE_(\d+\.\d+)$') { $assoc = $Matches[1] }
                $info = Get-UnrealEngineInfo -Path $dir.FullName -Association $assoc -Source 'Folder scan'
                if ($info) { [void]$found.Add($info) }
            }
        }
    }

    # de-duplicate by path, prefer entries that know their association
    $found | Group-Object { $_.Path.ToLowerInvariant() } | ForEach-Object {
        $withAssoc = $_.Group | Where-Object { $_.Association } | Select-Object -First 1
        if ($withAssoc) { $withAssoc } else { $_.Group[0] }
    } | Sort-Object { [version]$_.Version } -Descending
}

function Get-EngineAssociation {
    param([Parameter(Mandatory)][string]$EnginePath)
    $target = (Resolve-Path -LiteralPath $EnginePath).Path.TrimEnd('\').ToLowerInvariant()
    $match = Get-UnrealEngines | Where-Object { $_.Path.TrimEnd('\').ToLowerInvariant() -eq $target } | Select-Object -First 1
    if ($match) { return $match.Association }
    return ''
}

function Get-TemplateDisplayName {
    param([string]$TemplateDefsPath)
    if (-not (Test-Path -LiteralPath $TemplateDefsPath)) { return '' }
    foreach ($line in [IO.File]::ReadAllLines($TemplateDefsPath)) {
        if ($line -match '^LocalizedDisplayNames=\(Language="en",Text="([^"]+)"\)') { return $Matches[1] }
    }
    return ''
}

# Start map and game mode blueprint of a variant folder whose files end up in /Game/<GameRel>:
# Map (/Game/... without the object suffix), GameMode (/Game/...BP_x.BP_x_C or '' when there is no single game mode blueprint).
function Get-VariantStartAssets {
    param([Parameter(Mandatory)][string]$Dir, [Parameter(Mandatory)][string]$GameRel)
    $root = (Resolve-Path -LiteralPath $Dir).Path.TrimEnd('\')
    $toGame = { param($f) ("/Game/$GameRel/" + $f.FullName.Substring($root.Length + 1).Replace('\', '/')) -replace '\.[^./]+$', '' }
    $map = Get-ChildItem -LiteralPath $root -Recurse -Filter '*.umap' -File | Sort-Object { $_.FullName.Length } | Select-Object -First 1
    $gm = @(Get-ChildItem -LiteralPath $root -Recurse -Filter 'BP_*GameMode*.uasset' -File)
    $gmPath = ''
    if ($gm.Count -eq 1) { $p = & $toGame $gm[0]; $gmPath = "$p.$([IO.Path]::GetFileNameWithoutExtension($gm[0].Name))_C" }
    [pscustomobject]@{ Map = $(if ($map) { & $toGame $map } else { '' }); GameMode = $gmPath }
}

# Genre variants of a template - the editor's "Variants" dropdown (UE 5.6+). Two layouts:
# * C++ templates: all variants are inside the template (Content\Variant_<Name>\...\<Level>.umap) and always copied;
#   the variant only picks the start map / game mode.
# * Blueprint templates: Config\TemplateDefs.ini lists Variants=(Name=...,SharedContentPacks=((MountName="Variant_X")...)),
#   the packs live in Templates\TemplateResources\<DetailLevel>\Variant_X and are copied into /Game/Variant_X only for the
#   chosen variant ("All" = every pack, no own start map).
# Returns Name, DisplayName, Description, Folder, Map, GameMode (see Get-VariantStartAssets) and Packs (Mount, Levels; empty for C++).
function Get-TemplateVariants {
    param([Parameter(Mandatory)][string]$TemplateDir)

    $content = Join-Path $TemplateDir 'Content'
    foreach ($dir in Get-ChildItem -LiteralPath $content -Directory -Filter 'Variant_*' -ErrorAction SilentlyContinue | Sort-Object Name) {
        $assets = Get-VariantStartAssets -Dir $dir.FullName -GameRel $dir.Name
        if (-not $assets.Map) { continue }
        $name = $dir.Name.Substring('Variant_'.Length)
        [pscustomobject]@{
            Name        = $name
            DisplayName = $name
            Description = ''
            Folder      = $dir.Name
            Map         = $assets.Map
            GameMode    = $assets.GameMode
            Packs       = @()
        }
    }

    $defs = Join-Path $TemplateDir 'Config\TemplateDefs.ini'
    if (-not (Test-Path -LiteralPath $defs)) { return }
    $resources = Join-Path (Split-Path -Parent $TemplateDir) 'TemplateResources'
    foreach ($line in [IO.File]::ReadAllLines($defs)) {
        if ($line -notmatch '^Variants=\(Name="([^"]+)"') { continue }   # commented lines start with ';'
        $name = $Matches[1]
        $display = if ($line -match 'LocalizedDisplayNames=\(\(Language="en",Text="([^"]*)"') { $Matches[1] } else { $name }
        $descr = if ($line -match 'LocalizedDescriptions=\(\(Language="en",Text="([^"]*)"') { $Matches[1] } else { '' }
        $at = $line.IndexOf('SharedContentPacks=')
        $packs = @()
        if ($at -ge 0) {
            # one pack = "(DetailLevels=(Standard),MountName="Variant_X")", keys in any order
            foreach ($m in [regex]::Matches($line.Substring($at), '\((?:[^()]|\([^()]*\))*MountName="[^"]+"(?:[^()]|\([^()]*\))*\)')) {
                $body = $m.Value
                $mount = ([regex]::Match($body, 'MountName="([^"]+)"')).Groups[1].Value
                $levels = @()
                $lm = [regex]::Match($body, 'DetailLevels=\(([^)]*)\)')
                if ($lm.Success) { $levels = @($lm.Groups[1].Value -split ',' | ForEach-Object { $_.Trim().Trim('"') } | Where-Object { $_ }) }
                $packs += [pscustomobject]@{ Mount = $mount; Levels = $levels }
            }
        }
        if (-not $packs) { continue }
        # one Variant_* pack (helper packs like Weapons / Input aside) -> its level and game mode are the start ones;
        # several ("All") -> the template's own level stays
        $assets = [pscustomobject]@{ Map = ''; GameMode = '' }
        $main = @($packs | Where-Object { $_.Mount -like 'Variant_*' })
        if ($main.Count -ne 1 -and $packs.Count -eq 1) { $main = @($packs) }
        if ($main.Count -eq 1) {
            foreach ($level in @($main[0].Levels) + @('Standard', 'High')) {
                $packContent = Join-Path $resources "$level\$($main[0].Mount)\Content"
                if (Test-Path -LiteralPath $packContent) { $assets = Get-VariantStartAssets -Dir $packContent -GameRel $main[0].Mount; break }
            }
        }
        [pscustomobject]@{
            Name        = $name
            DisplayName = $display
            Description = $descr
            Folder      = (($packs | ForEach-Object Mount) -join ', ')
            Map         = $assets.Map
            GameMode    = $assets.GameMode
            Packs       = $packs
        }
    }
}

function Get-UnrealTemplates {
    param([Parameter(Mandatory)][string]$EnginePath, [ValidateSet('Cpp', 'Blueprint')][string]$Type = 'Cpp')

    $templatesDir = Join-Path $EnginePath 'Templates'
    foreach ($dir in Get-ChildItem -LiteralPath $templatesDir -Directory -Filter 'TP_*' -ErrorAction SilentlyContinue) {
        if ($dir.Name -in 'TP_Blank', 'TP_BlankBP') { continue }  # used for the empty MainLevel option
        $defs = Join-Path $dir.FullName 'Config\TemplateDefs.ini'
        if (-not (Test-Path -LiteralPath $defs)) { continue }
        if (-not (Test-Path -LiteralPath (Join-Path $dir.FullName "$($dir.Name).uproject"))) { continue }
        $hasSource = Test-Path -LiteralPath (Join-Path $dir.FullName 'Source')
        if ($Type -eq 'Cpp' -and -not $hasSource) { continue }
        if ($Type -eq 'Blueprint' -and $hasSource) { continue }

        $category = ''
        foreach ($line in [IO.File]::ReadAllLines($defs)) { if ($line -match '^Categories=(.+)$') { $category = $Matches[1].Trim(); break } }
        $variants = @(Get-TemplateVariants -TemplateDir $dir.FullName)

        [pscustomobject]@{
            Name        = $dir.Name
            DisplayName = Get-TemplateDisplayName $defs
            Category    = $category
            Variants    = @($variants | ForEach-Object Name)
            # display name + description (Blueprint templates have them in TemplateDefs.ini) for the question to the user
            VariantInfo = @($variants | ForEach-Object { [pscustomobject]@{ Name = $_.Name; DisplayName = $_.DisplayName; Description = $_.Description } })
        }
    }
}
