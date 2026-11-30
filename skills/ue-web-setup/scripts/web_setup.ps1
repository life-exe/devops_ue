# Copyright LifeEXE. All Rights Reserved.
# Sets up an Unreal Engine 5.9+ project for the web (Wasm: WebAssembly + WebGPU):
# emscripten SDK, .uproject plugin rules, Wasm project settings, devops_ue web scripts, engine web skills,
# SDK verification, optional editor build and packaging. Blueprint-only projects need no C++ module: they run the
# engine's UnrealGame (prebuilt in an installed engine); -AddCppModule adds one only when the user wants C++ code.
#
#   web_setup.ps1 -ProjectPath C:\Projects\MyGame -StartMode Click
#   web_setup.ps1 -ProjectPath C:\Projects\MyGame -CheckOnly
[CmdletBinding()]
param(
    [string]$ProjectPath = '.',
    [string]$EnginePath = '',
    [string]$EmsdkDir = 'C:\emsdk',
    [switch]$SkipEmsdk,
    [switch]$InstallPlaywright,
    [string]$PageTitle = '',
    [ValidateSet('', 'Auto', 'Click')][string]$StartMode = '',
    [ValidateSet('', 'Warn', 'Block', 'Allow')][string]$MobileDevices = '',
    [switch]$ForwardOnly,
    [switch]$InjectIsolationHeaders,
    [string[]]$WebSetting = @(),
    [switch]$KeepAIAssistant,
    # Blueprint-only projects: add a C++ module - optional, the web does not need it (only when the user wants C++ code)
    [switch]$AddCppModule,
    [switch]$SkipEngineSkills,
    [switch]$SkipVerify,
    [switch]$BuildEditor,
    [ValidateSet('', 'Development', 'Shipping', 'Test')][string]$Package = '',
    [switch]$CheckOnly
)

$ErrorActionPreference = 'Stop'
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$Warnings = New-Object System.Collections.ArrayList
$Status = [ordered]@{}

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
function Invoke-Exe([string]$FilePath, [string]$Arguments) {
    $p = Start-Process -FilePath $FilePath -ArgumentList $Arguments -NoNewWindow -Wait -PassThru
    $p.WaitForExit()
    return $p.ExitCode
}
function Invoke-Bat([string]$BatPath, [string]$Arguments = '') {
    return Invoke-Exe $env:ComSpec "/d /s /c `"`"$BatPath`" $Arguments < nul`""
}

function Get-IniLines([string]$Path) {
    $lines = New-Object System.Collections.Generic.List[string]
    if (Test-Path -LiteralPath $Path) { $lines.AddRange([string[]]([IO.File]::ReadAllLines($Path))) }
    return , $lines
}
function Find-IniSection($Lines, [string]$Section) {
    $start = -1
    for ($i = 0; $i -lt $Lines.Count; $i++) { if ($Lines[$i].Trim() -eq "[$Section]") { $start = $i; break } }
    if ($start -lt 0) { return @(-1, -1) }
    $end = $Lines.Count
    for ($i = $start + 1; $i -lt $Lines.Count; $i++) { if ($Lines[$i].Trim() -match '^\[.+\]$') { $end = $i; break } }
    return @($start, $end)
}
function Set-IniValue([string]$Path, [string]$Section, [string]$Key, [string]$Value) {
    $lines = Get-IniLines $Path
    $range = Find-IniSection $lines $Section
    if ($range[0] -lt 0) {
        if ($lines.Count -gt 0 -and $lines[$lines.Count - 1].Trim() -ne '') { $lines.Add('') }
        $lines.Add("[$Section]"); $lines.Add("$Key=$Value")
    }
    else {
        $done = $false
        for ($i = $range[0] + 1; $i -lt $range[1]; $i++) {
            if ($lines[$i] -match "^\s*$([regex]::Escape($Key))\s*=") { $lines[$i] = "$Key=$Value"; $done = $true; break }
        }
        if (-not $done) {
            $at = $range[1]; while ($at -gt $range[0] + 1 -and $lines[$at - 1].Trim() -eq '') { $at-- }
            $lines.Insert($at, "$Key=$Value")
        }
    }
    [IO.File]::WriteAllLines($Path, $lines, $Utf8NoBom)
}
function Add-IniLine([string]$Path, [string]$Section, [string]$Line) {
    $lines = Get-IniLines $Path
    if ($lines -contains $Line) { return }
    $range = Find-IniSection $lines $Section
    if ($range[0] -lt 0) {
        if ($lines.Count -gt 0 -and $lines[$lines.Count - 1].Trim() -ne '') { $lines.Add('') }
        $lines.Add("[$Section]"); $lines.Add($Line)
    }
    else {
        $at = $range[1]; while ($at -gt $range[0] + 1 -and $lines[$at - 1].Trim() -eq '') { $at-- }
        $lines.Insert($at, $Line)
    }
    [IO.File]::WriteAllLines($Path, $lines, $Utf8NoBom)
}
function Get-IniValue([string]$Path, [string]$Key) {
    if (-not (Test-Path -LiteralPath $Path)) { return '' }
    foreach ($l in [IO.File]::ReadAllLines($Path)) { if ($l -match "^\s*$([regex]::Escape($Key))\s*=\s*(.*)$") { return $Matches[1].Trim() } }
    return ''
}

function Resolve-EngineFromAssociation([string]$Association) {
    if (-not $Association) { return '' }
    foreach ($root in 'HKLM:\SOFTWARE\EpicGames\Unreal Engine', 'HKLM:\SOFTWARE\WOW6432Node\EpicGames\Unreal Engine') {
        $key = Join-Path $root $Association
        if (Test-Path $key) { $dir = (Get-ItemProperty $key).InstalledDirectory; if ($dir -and (Test-Path -LiteralPath $dir)) { return $dir } }
    }
    $builds = 'HKCU:\Software\Epic Games\Unreal Engine\Builds'
    if (Test-Path $builds) {
        $v = (Get-ItemProperty $builds).$Association
        if ($v -and (Test-Path -LiteralPath $v)) { return $v }
    }
    # folder scan from the sibling ue-create-project skill
    $common = Join-Path $PSScriptRoot '..\..\ue-create-project\scripts\ue_common.ps1'
    if (Test-Path -LiteralPath $common) {
        . $common
        $match = Get-UnrealEngines | Where-Object { $_.MajorMinor -eq $Association -or $_.Association -eq $Association } | Select-Object -First 1
        if ($match) { return $match.Path }
    }
    return ''
}

function Get-EmsdkVersion([string]$Dir) {
    if (-not $Dir) { return '' }
    $file = Join-Path $Dir 'upstream\emscripten\emscripten-version.txt'
    if (-not (Test-Path -LiteralPath $file)) { return '' }
    return (Read-Text $file).Trim().Trim('"')
}
function Test-Emsdk([string]$Dir, [string]$Version) {
    if ((Get-EmsdkVersion $Dir) -ne $Version) { return $false }
    $emDir = Join-Path $Dir 'upstream\emscripten'
    foreach ($launcher in 'em++.exe', 'em++.bat', 'em++.py', 'em++') { if (Test-Path -LiteralPath (Join-Path $emDir $launcher)) { return $true } }
    return $false
}

# ---------------------------------------------------------------------------------------------
Write-Step 'Project and engine'

$ProjectPath = (Resolve-Path -LiteralPath $ProjectPath).Path
if ($ProjectPath -like '*.uproject') { $UProjectPath = $ProjectPath; $ProjectRoot = Split-Path -Parent $ProjectPath }
else {
    $ProjectRoot = $ProjectPath
    $found = @(Get-ChildItem -LiteralPath $ProjectRoot -Filter '*.uproject' -File)
    if ($found.Count -ne 1) { throw "Expected exactly one .uproject in $ProjectRoot (found $($found.Count)). Pass -ProjectPath <file.uproject>." }
    $UProjectPath = $found[0].FullName
}
$ProjectName = [IO.Path]::GetFileNameWithoutExtension($UProjectPath)
$uproject = Read-Text $UProjectPath | ConvertFrom-Json
$configBat = Join-Path $ProjectRoot 'devops_data\config.bat'
Test-SkillCopy (Join-Path $ProjectRoot 'devops_ue')

if (-not $EnginePath -and (Test-Path -LiteralPath $configBat)) {
    $EnginePath = ((Read-Text $configBat) -split "`r?`n" | Where-Object { $_ -match '^set EnginePath=(.+)$' } | ForEach-Object { $Matches[1].Trim() } | Select-Object -First 1)
    if ($EnginePath -and -not (Test-Path -LiteralPath (Join-Path $EnginePath 'Engine'))) { $EnginePath = '' }
}
if (-not $EnginePath) { $EnginePath = Resolve-EngineFromAssociation $uproject.EngineAssociation }
if (-not $EnginePath) { throw "Engine not found for association '$($uproject.EngineAssociation)'. Pass -EnginePath." }
$EnginePath = (Resolve-Path -LiteralPath $EnginePath).Path.TrimEnd('\')

$buildVersion = Read-Text (Join-Path $EnginePath 'Engine\Build\Build.version') | ConvertFrom-Json
$engineVersion = [version]"$($buildVersion.MajorVersion).$($buildVersion.MinorVersion)"
$WasmPlatform = Join-Path $EnginePath 'Engine\Platforms\Wasm'
if ($engineVersion -lt [version]'5.9') { throw "Web (Wasm) needs Unreal Engine 5.9+, engine is $engineVersion ($EnginePath)" }
if (-not (Test-Path -LiteralPath $WasmPlatform)) { throw "Engine has no Wasm platform: $WasmPlatform is missing (install the web libraries / use a source build with Engine\Platforms\Wasm)" }

$sdkJson = Read-Text (Join-Path $WasmPlatform 'Config\Wasm_SDK.json') | ConvertFrom-Json
$EmsdkVersion = $sdkJson.MainVersion
$EnginePython = Join-Path $EnginePath 'Engine\Binaries\ThirdParty\Python3\Win64\python.exe'

$isCpp = (Test-Path -LiteralPath (Join-Path $ProjectRoot 'Source')) -and ($uproject.PSObject.Properties['Modules'] -and @($uproject.Modules).Count -gt 0)
Write-Host "Project: $UProjectPath ($(if ($isCpp) { 'C++' } else { 'Blueprint-only' }))"
Write-Host "Engine : $EnginePath ($($buildVersion.MajorVersion).$($buildVersion.MinorVersion).$($buildVersion.PatchVersion))"
Write-Host "emsdk  : required $EmsdkVersion"

# ---------------------------------------------------------------------------------------------
Write-Step "Emscripten SDK $EmsdkVersion"

$wasmRoot = $env:WASM_EMSDK_ROOT
if (-not $wasmRoot) { $wasmRoot = [Environment]::GetEnvironmentVariable('WASM_EMSDK_ROOT', 'User') }
$emsdkVar = $env:EMSDK
if (-not $emsdkVar) { $emsdkVar = [Environment]::GetEnvironmentVariable('EMSDK', 'User') }

$emsdkOk = $false
if ($wasmRoot) {
    if (Test-Emsdk $wasmRoot $EmsdkVersion) { $emsdkOk = $true; Write-Host "  WASM_EMSDK_ROOT=$wasmRoot (ok)" }
    else { Write-Host "  WASM_EMSDK_ROOT=$wasmRoot has emscripten '$(Get-EmsdkVersion $wasmRoot)', need $EmsdkVersion" }
}
elseif ($emsdkVar) {
    if (Test-Emsdk $emsdkVar $EmsdkVersion) { $emsdkOk = $true; $wasmRoot = $emsdkVar; Write-Host "  EMSDK=$emsdkVar (ok)" }
    else { Add-Warning "Stale EMSDK=$emsdkVar (emscripten '$(Get-EmsdkVersion $emsdkVar)'): the engine would use it. WASM_EMSDK_ROOT will override it." }
}
elseif ($env:UE_SDKS_ROOT -and (Test-Path -LiteralPath (Join-Path $env:UE_SDKS_ROOT "HostWin64\Wasm\$EmsdkVersion"))) {
    $emsdkOk = $true; Write-Host "  AutoSDK: $env:UE_SDKS_ROOT\HostWin64\Wasm\$EmsdkVersion (WASM_EMSDK_ROOT/EMSDK must stay unset)"
}

if (-not $emsdkOk -and (Test-Emsdk $EmsdkDir $EmsdkVersion)) {
    $wasmRoot = $EmsdkDir; $emsdkOk = $true; Write-Host "  found $EmsdkDir (ok)"
    if (-not $CheckOnly) { [Environment]::SetEnvironmentVariable('WASM_EMSDK_ROOT', $EmsdkDir, 'User'); Write-Host "  WASM_EMSDK_ROOT=$EmsdkDir (user env)" }
}

if (-not $emsdkOk -and -not $CheckOnly -and -not $SkipEmsdk) {
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) { throw 'git is required to install emsdk' }
    if (-not (Test-Path -LiteralPath (Join-Path $EmsdkDir 'emsdk.bat'))) {
        Write-Host "  cloning emsdk to $EmsdkDir"
        git clone https://github.com/emscripten-core/emsdk.git $EmsdkDir
        if ($LASTEXITCODE -ne 0) { throw 'git clone emsdk failed' }
    }
    Write-Host "  emsdk install/activate $EmsdkVersion (downloads ~1 GB)"
    $code = Invoke-Exe $env:ComSpec "/d /s /c `"cd /d `"$EmsdkDir`" && emsdk.bat install $EmsdkVersion && emsdk.bat activate $EmsdkVersion < nul`""
    if ($code -ne 0 -or -not (Test-Emsdk $EmsdkDir $EmsdkVersion)) { throw "emsdk install $EmsdkVersion failed (code $code)" }
    [Environment]::SetEnvironmentVariable('WASM_EMSDK_ROOT', $EmsdkDir, 'User')
    $wasmRoot = $EmsdkDir; $emsdkOk = $true
    Write-Host "  installed, WASM_EMSDK_ROOT=$EmsdkDir (user env)"
}
if ($wasmRoot -and $emsdkOk) { $env:WASM_EMSDK_ROOT = $wasmRoot }
$Status['emsdk'] = if ($emsdkOk) { "ok ($wasmRoot)" } else { 'missing' }
if (-not $emsdkOk) { Add-Warning "emscripten $EmsdkVersion is not installed (run without -SkipEmsdk/-CheckOnly or devops_ue\setup\setup_emsdk.bat)" }

# ---------------------------------------------------------------------------------------------
Write-Step 'Playwright (browser load test: webrun.py / run_page.py)'
function Test-Playwright {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { & $EnginePython -I -c 'import playwright' 2>$null | Out-Null; return ($LASTEXITCODE -eq 0) }
    finally { $ErrorActionPreference = $prev }
}
$playwrightOk = Test-Playwright
if (-not $playwrightOk -and $InstallPlaywright -and -not $CheckOnly) {
    $req = Join-Path $WasmPlatform 'Build\Tools\web\requirements.txt'
    Write-Host "  pip install -r $req (engine Python)"
    $code = Invoke-Exe $EnginePython "-m pip install -r `"$req`""
    $playwrightOk = Test-Playwright
    if (-not $playwrightOk) {
        Add-Warning "pip install playwright failed (code $code). The engine Python is under $EnginePath - if that is Program Files, run the same command from an elevated (Administrator) terminal: `"$EnginePython`" -m pip install -r `"$req`""
    }
}
$Status['playwright'] = if ($playwrightOk) { 'ok' } else { 'missing (browser load test unavailable)' }
if ($playwrightOk) { Write-Host '  playwright ok' }
elseif (-not $InstallPlaywright) { Add-Warning 'Playwright is not installed in the engine Python: webrun.py load tests cannot run (re-run with -InstallPlaywright)' }

# ---------------------------------------------------------------------------------------------
Write-Step 'Blueprint-only check'

# A Blueprint-only project runs the engine's UnrealGame on the web (GettingStarted.md): an installed engine needs its prebuilt
# one (Engine\Binaries\Wasm\UnrealGame.target = Development, UnrealGame-Wasm-<Config>.target), a source engine builds it.
$installedEngine = Test-Path -LiteralPath (Join-Path $EnginePath 'Engine\Build\InstalledBuild.txt')
function Get-UnrealGameReceipt([string]$Config) { if ($Config -eq 'Development') { 'UnrealGame.target' } else { "UnrealGame-Wasm-$Config.target" } }
$prebuiltConfigs = @(foreach ($c in 'Development', 'DebugGame', 'Shipping', 'Test') {
        if (Test-Path -LiteralPath (Join-Path $EnginePath "Engine\Binaries\Wasm\$(Get-UnrealGameReceipt $c)")) { $c }
    })
if ($isCpp) { Write-Host '  C++ project (ok)'; $Status['cpp'] = 'ok' }
elseif (-not $AddCppModule) {
    if (-not $installedEngine) {
        Write-Host '  Blueprint-only: the source engine builds UnrealGame for Wasm (-build), no C++ module needed'
        $Status['cpp'] = 'Blueprint-only (ok: UnrealGame built by the engine)'
    }
    elseif ($prebuiltConfigs) {
        Write-Host "  Blueprint-only: runs the engine's prebuilt UnrealGame ($($prebuiltConfigs -join ', ')), no C++ module needed"
        $Status['cpp'] = "Blueprint-only (ok: prebuilt UnrealGame $($prebuiltConfigs -join '/'))"
        if ($Package -and $Package -notin $prebuiltConfigs) { Add-Warning "This engine has no prebuilt UnrealGame for Wasm ${Package}: package Development or Shipping instead (or use a source-built engine)." }
    }
    else {
        $Status['cpp'] = 'Blueprint-only: no prebuilt UnrealGame for Wasm'
        Add-Warning "Blueprint-only project, but the engine has no prebuilt UnrealGame for Wasm ($EnginePath\Engine\Binaries\Wasm\UnrealGame*.target): reinstall the engine with the web (Wasm) libraries, use a source build, or add a C++ module (-AddCppModule)."
    }
}
elseif (-not $CheckOnly) {
    $copyright = Get-IniValue (Join-Path $ProjectRoot 'Config\DefaultGame.ini') 'CopyrightNotice'
    if (-not $copyright -and (Test-Path -LiteralPath $configBat)) {
        $line = (Read-Text $configBat) -split "`r?`n" | Where-Object { $_ -match '^set COPYRIGHT_LINE=//\s*(.+)$' } | ForEach-Object { $Matches[1] } | Select-Object -First 1
        if ($line -and $line -notmatch 'My game copyright') { $copyright = $line }
    }
    if (-not $copyright) { $copyright = "Copyright $ProjectName. All Rights Reserved." }
    $copyrightLine = "// $copyright"

    $blankSource = Join-Path $EnginePath 'Templates\TP_Blank\Source'
    if (-not (Test-Path -LiteralPath $blankSource)) { throw "C++ template not found: $blankSource" }
    foreach ($file in Get-ChildItem -LiteralPath $blankSource -Recurse -File) {
        $rel = $file.FullName.Substring($blankSource.Length + 1) -replace 'TP_Blank', $ProjectName
        $text = (Read-Text $file.FullName).Replace('TP_BLANK', $ProjectName.ToUpperInvariant()) -replace 'TP_Blank', $ProjectName
        $text = [regex]::Replace($text, '^\s*//[^\r\n]*Copyright[^\r\n]*', $copyrightLine.Replace('$', '$$'))
        $dest = Join-Path $ProjectRoot "Source\$rel"
        if (-not (Test-Path -LiteralPath $dest)) { Write-Text $dest $text; Write-Host "  created Source\$rel" }
    }
    $api = "$($ProjectName.ToUpperInvariant())_API"
    $gmH = Join-Path $ProjectRoot "Source\$ProjectName\${ProjectName}GameMode.h"
    if (-not (Test-Path -LiteralPath $gmH)) {
        Write-Text $gmH "$copyrightLine`r`n`r`n#pragma once`r`n`r`n#include `"CoreMinimal.h`"`r`n#include `"GameFramework/GameModeBase.h`"`r`n#include `"${ProjectName}GameMode.generated.h`"`r`n`r`nUCLASS()`r`nclass $api A${ProjectName}GameMode : public AGameModeBase`r`n{`r`n    GENERATED_BODY()`r`n};`r`n"
        Write-Text (Join-Path $ProjectRoot "Source\$ProjectName\${ProjectName}GameMode.cpp") "$copyrightLine`r`n`r`n#include `"${ProjectName}GameMode.h`"`r`n"
        Write-Host "  created A${ProjectName}GameMode (the project keeps its current default game mode)"
    }
    & $EnginePython -I (Join-Path $PSScriptRoot 'uproject_web_ready.py') $UProjectPath --add-module $ProjectName $(if ($KeepAIAssistant) { '--keep-ai-assistant' })
    $isCpp = $true
    $Status['cpp'] = "C++ module $ProjectName added"
    $BuildEditor = $true  # the editor can't open the project until the module is built
}

# ---------------------------------------------------------------------------------------------
Write-Step '.uproject plugin rules'
if ($CheckOnly) {
    $names = @(); if ($uproject.PSObject.Properties['Plugins']) { $names = @($uproject.Plugins) }
    # older setups denied the online subsystems on Wasm; UE 5.9 keeps them (IpNetDriver) - the real run removes the deny
    foreach ($p in 'OnlineSubsystemUtils', 'OnlineSubsystemNull') {
        $e = $names | Where-Object { $_.Name -eq $p } | Select-Object -First 1
        if ($e -and $e.PSObject.Properties['PlatformDenyList'] -and @($e.PlatformDenyList) -contains 'Wasm') {
            Add-Warning "$p is denied on Wasm (old setup): the web loses IpNetDriver and a Blueprint-only project builds code; the setup run removes it"
        }
    }
    $at = $names | Where-Object { $_.Name -eq 'AllToolsets' -and -not $_.Enabled } | Select-Object -First 1
    if ($at -and -not $isCpp) { Add-Warning 'AllToolsets is disabled (old setup): the Blueprint-only project builds a temporary code target (~25 min) instead of the prebuilt UnrealGame; the setup run removes the entry' }
}
else {
    & $EnginePython -I (Join-Path $PSScriptRoot 'uproject_web_ready.py') $UProjectPath $(if ($KeepAIAssistant) { '--keep-ai-assistant' })
    if ($LASTEXITCODE -ne 0) { throw 'uproject_web_ready.py failed' }
}

# ---------------------------------------------------------------------------------------------
Write-Step 'Wasm project settings (Config/DefaultEngine.ini)'

$defaultEngine = Join-Path $ProjectRoot 'Config\DefaultEngine.ini'
$defaultGame = Join-Path $ProjectRoot 'Config\DefaultGame.ini'
$wasmSection = '/Script/WasmTargetPlatform.WasmTargetSettings'

$gameMap = Get-IniValue $defaultEngine 'GameDefaultMap'
if (-not $gameMap -or $gameMap -like '/Engine/*') { Add-Warning "GameDefaultMap is '$gameMap': set the game's start map (Project Settings > Maps & Modes)" }
$mobileHdr = Get-IniValue $defaultEngine 'r.MobileHDR'
if ($mobileHdr -match '^(False|0)$' -and -not $ForwardOnly) { Add-Warning 'r.MobileHDR=False: the deferred tier cannot run, consider -ForwardOnly' }

if (-not $CheckOnly) {
    if (-not $PageTitle -and -not (Get-IniValue $defaultEngine 'PageTitle')) { $PageTitle = $ProjectName }
    if ($PageTitle) { Set-IniValue $defaultEngine $wasmSection 'PageTitle' $PageTitle }
    if ($StartMode) { Set-IniValue $defaultEngine $wasmSection 'StartMode' $StartMode }
    if ($MobileDevices) { Set-IniValue $defaultEngine $wasmSection 'MobileDevices' $MobileDevices }
    if ($ForwardOnly) { Set-IniValue $defaultEngine $wasmSection 'bTargetMobileDeferredTier' 'False' }
    if ($InjectIsolationHeaders) { Set-IniValue $defaultEngine $wasmSection 'bInjectIsolationHeaders' 'True' }
    foreach ($kv in $WebSetting) {
        if ($kv -notmatch '^([A-Za-z_][A-Za-z0-9_]*)=(.*)$') { Add-Warning "Bad -WebSetting '$kv' (expected Key=Value)"; continue }
        Set-IniValue $defaultEngine $wasmSection $Matches[1] $Matches[2]
    }
    if ($gameMap -like '/Game/*') {
        $mapPackage = $gameMap -replace '\.[^./]+$', ''
        Add-IniLine $defaultGame '/Script/UnrealEd.ProjectPackagingSettings' "+MapsToCook=(FilePath=`"$mapPackage`")"
    }
    $lines = Get-IniLines $defaultEngine
    $range = Find-IniSection $lines $wasmSection
    if ($range[0] -ge 0) { for ($i = $range[0]; $i -lt $range[1]; $i++) { if ($lines[$i].Trim()) { Write-Host "  $($lines[$i])" } } }
}

# ---------------------------------------------------------------------------------------------
Write-Step 'devops_ue web scripts, engine web skills, AGENTS.md'

$devopsUe = Join-Path $ProjectRoot 'devops_ue'
if (Test-Path -LiteralPath (Join-Path $devopsUe 'setup')) {
    if (-not $CheckOnly) {
        if (-not (Test-Path -LiteralPath $configBat)) { Invoke-Bat (Join-Path $devopsUe 'setup.bat') | Out-Null }
        foreach ($name in 'package_wasm', 'run_wasm', 'setup_emsdk') {
            $src = Join-Path $devopsUe "setup\$name.template"
            $dst = Join-Path $ProjectRoot "$name.bat"
            if ((Test-Path -LiteralPath $src) -and -not (Test-Path -LiteralPath $dst)) { Copy-Item -LiteralPath $src -Destination $dst; Write-Host "  $name.bat" }
        }
        if (Test-Path -LiteralPath $configBat) {
            $cfg = Read-Text $configBat
            $cfgEngine = ($cfg -split "`r?`n" | Where-Object { $_ -match '^set EnginePath=(.+)$' } | ForEach-Object { $Matches[1].Trim() } | Select-Object -First 1)
            if ($cfgEngine -ne $EnginePath) {
                $cfg = [regex]::Replace($cfg, '(?m)^set EnginePath=[^\r\n]*', ("set EnginePath=$EnginePath").Replace('$', '$$'))
                Write-Text $configBat $cfg
                Write-Host "  devops_data\config.bat: EnginePath=$EnginePath"
            }
        }
    }
}
else { Add-Warning 'devops_ue is not in the project: package_wasm.bat/run_wasm.bat were not added (git submodule add https://github.com/life-exe/devops_ue)' }

if (-not $SkipEngineSkills -and -not $CheckOnly) {
    $engineSkills = Join-Path $WasmPlatform 'Skills'
    # .claude\skills always; .agents\skills (Codex / OpenCode / Antigravity) too when the project has it
    $skillRels = @('.claude\skills')
    if (Test-Path -LiteralPath (Join-Path $ProjectRoot '.agents\skills')) { $skillRels += '.agents\skills' }
    foreach ($rel in $skillRels) {
        $skillsDst = Join-Path $ProjectRoot $rel
        foreach ($skill in Get-ChildItem -LiteralPath $engineSkills -Directory -ErrorAction SilentlyContinue) {
            if (-not (Test-Path -LiteralPath (Join-Path $skill.FullName 'SKILL.md'))) { continue }
            New-Item -ItemType Directory -Force -Path $skillsDst | Out-Null
            Copy-Item -LiteralPath $skill.FullName -Destination $skillsDst -Recurse -Force
            Write-Host "  $rel\$($skill.Name) (engine)"
        }
    }
}

$agents = Join-Path $ProjectRoot 'AGENTS.md'
if ((Test-Path -LiteralPath $agents) -and -not $CheckOnly) {
    $text = Read-Text $agents
    # a long --out puts webrun's Chrome profile (<out>\profile\...\Service Worker\CacheStorage\<hash>\<uuid>\...)
    # past MAX_PATH: the service worker cache fails and the boot test fails although the build is fine
    $webrunRule = "* ``webrun.py --out`` must be short (~40 characters max), e.g. ``%TEMP%\wr_<name>`` or ``<project>\Saved\wr\<name>``; " +
        "a long path breaks the service worker cache in its Chrome profile. Symptom: ``The game script could not be loaded`` / " +
        "``net::ERR_FAILED`` while ``?sw=0`` passes. Same for folders a zip is extracted to for a test.`r`n"
    $tutorialUrl = 'https://dev.epicgames.com/community/learning/tutorials/k8z03/unreal-engine-getting-started-with-ue-5-9-on-the-web-wasm'
    $tutorialLine = "* Epic tutorial: [Getting started with UE 5.9 on the web (Wasm)]($tutorialUrl).`r`n"
    # uploads are what ue-web-deploy is for - with a dry run and an explicit yes, Shipping only
    $uploadRule = "* Upload builds only with the ue-web-deploy skill: dry run first, then an explicit yes from the user for every upload; only Shipping builds go public, Development builds never.`r`n"
    $oldUploadRule = '(?m)^\* Never upload builds; Development builds are not for the public\.[ \t]*\r?\n?'
    if ($text -notmatch '(?m)^## Web') {
        $text = $text.TrimEnd() + "`r`n`r`n## Web (Wasm)`r`n`r`n" +
            "* Engine docs: ``$WasmPlatform\Docs`` (GettingStarted.md first); skills ``web-deploy``, ``web-perf-hillclimb``, ``web-texture-sets`` in ``.claude/skills``.`r`n" +
            $tutorialLine +
            "* Settings: ``[$wasmSection]`` in ``Config/DefaultEngine.ini``.`r`n" +
            "* Package: ``package_wasm.bat [Development|Shipping]`` (output ``Build\Wasm``), run locally: ``run_wasm.bat`` (never open index.html from disk).`r`n" +
            "* Requires emscripten $EmsdkVersion (``WASM_EMSDK_ROOT``); a Blueprint-only project needs no C++ module (it runs the engine's UnrealGame); do not disable plugins the engine enables by default (``AllToolsets``, ``OnlineSubsystemUtils``/``OnlineSubsystemNull``): it makes a Blueprint-only project build code (~25 min).`r`n" +
            $webrunRule +
            $uploadRule
        Write-Text $agents $text
        Write-Host '  AGENTS.md: Web section'
    }
    else {
        # existing Web section from an older setup: replace the old upload ban, add the lines it lacks at the end
        if ($text -match $oldUploadRule) {
            $text = [regex]::Replace($text, $oldUploadRule, $uploadRule.Replace('$', '$$'))
            Write-Text $agents $text
            Write-Host '  AGENTS.md: "Never upload builds" replaced by the ue-web-deploy rule'
        }
        # older setups wrote "Requires emscripten ... and a C++ module" - wrong: Blueprint-only projects run the engine's UnrealGame
        $oldCppRule = '(`WASM_EMSDK_ROOT`\)) and a C\+\+ module;'
        if ($text -match $oldCppRule) {
            $text = [regex]::Replace($text, $oldCppRule, '$1; a Blueprint-only project needs no C++ module (it runs the engine''s UnrealGame);')
            Write-Text $agents $text
            Write-Host '  AGENTS.md: "and a C++ module" requirement removed (Blueprint-only projects run UnrealGame)'
        }
        # older setups wrote "keep AllToolsets off and online subsystems denied for Wasm" - both force a code build of a
        # Blueprint-only project, and UE 5.9 keeps the online subsystems (IpNetDriver)
        $oldPluginRule = 'keep `AllToolsets` off(?: and online subsystems denied for Wasm)?\.'
        if ($text -match $oldPluginRule) {
            $text = [regex]::Replace($text, $oldPluginRule, 'do not disable plugins the engine enables by default (`AllToolsets`, `OnlineSubsystemUtils`/`OnlineSubsystemNull`): it makes a Blueprint-only project build code (~25 min).')
            Write-Text $agents $text
            Write-Host '  AGENTS.md: old AllToolsets / online subsystems rule replaced'
        }
        $missing = @()
        if ($text -notmatch 'Upload builds only with the ue-web-deploy skill') { $missing += $uploadRule }
        if ($text -notmatch 'webrun\.py --out') { $missing += $webrunRule }
        if ($text -notmatch [regex]::Escape($tutorialUrl)) { $missing += $tutorialLine }
        if ($missing.Count -gt 0) {
            $m = [regex]::Match($text, '(?ms)^## Web.*?(?=^## |\z)')
            $section = $m.Value.TrimEnd() + "`r`n" + ($missing -join '')
            $rest = $text.Substring($m.Index + $m.Length)
            $text = $text.Substring(0, $m.Index) + $section + $(if ($rest) { "`r`n" + $rest } else { '' })
            Write-Text $agents $text
            Write-Host "  AGENTS.md: $($missing.Count) line(s) added to the Web section"
        }
    }
}

# ---------------------------------------------------------------------------------------------
if (-not $SkipVerify -and $emsdkOk) {
    Write-Step 'Turnkey VerifySdk -platform=Wasm'
    $runUat = Join-Path $EnginePath 'Engine\Build\BatchFiles\RunUAT.bat'
    $code = Invoke-Bat $runUat 'Turnkey -command=VerifySdk -platform=Wasm -unattended'
    $Status['VerifySdk'] = if ($code -eq 0) { 'ok' } else { "failed (code $code)" }
    if ($code -ne 0) { Add-Warning "VerifySdk failed (code $code)" }
}

# ---------------------------------------------------------------------------------------------
if ($BuildEditor -and $isCpp -and -not $CheckOnly) {
    $genBat = Join-Path $ProjectRoot 'generate_project_files.bat'
    if (Test-Path -LiteralPath $genBat) { Write-Step 'Generating project files'; Invoke-Bat $genBat | Out-Null }
    Write-Step "Building ${ProjectName}Editor Win64 Development"
    $code = Invoke-Bat (Join-Path $EnginePath 'Engine\Build\BatchFiles\Build.bat') "${ProjectName}Editor Win64 Development -Project=`"$UProjectPath`" -WaitMutex"
    $Status['editor build'] = if ($code -eq 0) { 'ok' } else { "failed (code $code)" }
    if ($code -ne 0) { Add-Warning "Editor build failed (code $code)" }
}

# ---------------------------------------------------------------------------------------------
if ($Package -and -not $CheckOnly) {
    if (-not $emsdkOk) { Add-Warning 'Packaging skipped: emscripten SDK is missing' }
    elseif (-not $isCpp -and $installedEngine -and $Package -notin $prebuiltConfigs) { Add-Warning "Packaging skipped: Blueprint-only project and no prebuilt UnrealGame for Wasm $Package in this engine" }
    else {
        Write-Step "Packaging for Wasm ($Package) - $(if ($isCpp) { 'C++ link and cook take a while' } else { "Blueprint-only: the engine's UnrealGame + cook" })"
        $archive = Join-Path $ProjectRoot 'Build\Wasm'
        $runUat = Join-Path $EnginePath 'Engine\Build\BatchFiles\RunUAT.bat'
        # engine plugins with binaries of another engine build (Fab) stop the headless cooker: cook without them
        $cookerOptions = '-unattended -nopause -nosplash -nullrhi'
        $commonPs = Join-Path $PSScriptRoot '..\..\ue-create-project\scripts\ue_common.ps1'
        if (Test-Path -LiteralPath $commonPs) {
            . $commonPs
            $stale = @(Get-HeadlessStalePlugins -EnginePath $EnginePath)
            if ($stale) { $cookerOptions += " -DisablePlugins=$(($stale | ForEach-Object Name) -join ',')"; Add-Warning (Get-StalePluginsNote $stale) }
        }
        $uatArgs = "BuildCookRun -project=`"$UProjectPath`" -platform=Wasm -clientconfig=$Package " +
            "-build -cook -stage -pak -iostore -package -archive -archivedirectory=`"$archive`" -unattended -utf8output " +
            "-AdditionalCookerOptions=`"$cookerOptions`""
        $code = Invoke-Bat $runUat $uatArgs
        # UAT puts the site (index.html) into the archive folder itself or into its Wasm subfolder depending on the engine version
        $stageDir = @("$archive\Wasm", $archive) | Where-Object { Test-Path -LiteralPath (Join-Path $_ 'index.html') } | Select-Object -First 1
        if (-not $stageDir) { $stageDir = $archive }
        # the engine leaves FileOpenOrder\ (open-order logs with build machine paths) in the public site folder:
        # not part of the game (not in wasm-manifest/wasm-cache), fails the release scan. Keep it next to Wasm-Debug.
        $openOrder = Join-Path $stageDir 'FileOpenOrder'
        if ($code -eq 0 -and (Test-Path -LiteralPath $openOrder)) {
            $openOrderDst = Join-Path (Split-Path -Parent $stageDir) 'Wasm-FileOpenOrder'
            if (Test-Path -LiteralPath $openOrderDst) { Remove-Item -LiteralPath $openOrderDst -Recurse -Force }
            Move-Item -LiteralPath $openOrder -Destination $openOrderDst
            Write-Host "  FileOpenOrder moved out of the public folder to $openOrderDst"
        }
        $Status['package'] = if ($code -eq 0) { "ok ($stageDir)" } else { "failed (code $code)" }
        if ($code -ne 0) { Add-Warning "Wasm packaging failed (code $code)" }
        elseif ($Package -ne 'Development') {
            $code = Invoke-Exe $EnginePython "-I `"$WasmPlatform\Build\Tools\deploy\check_stage.py`" `"$stageDir`""
            $Status['check_stage'] = if ($code -eq 0) { 'ok' } else { "failed (code $code)" }
            if ($code -ne 0) { Add-Warning 'check_stage.py failed' }
        }
    }
}

# ---------------------------------------------------------------------------------------------
Write-FinalStep 'Summary'
foreach ($k in $Status.Keys) { Write-Host ("  {0,-12} {1}" -f $k, $Status[$k]) }
if ($Warnings.Count -gt 0) {
    Write-Host 'Warnings:' -ForegroundColor Yellow
    foreach ($w in $Warnings) { Write-Host "  - $w" -ForegroundColor Yellow }
}
if ([Environment]::GetEnvironmentVariable('WASM_EMSDK_ROOT', 'User') -and -not $CheckOnly) {
    Write-Host 'Restart the editor and open terminals so they pick up WASM_EMSDK_ROOT.'
}

Write-Timing
