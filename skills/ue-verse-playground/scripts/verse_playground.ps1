# Copyright LifeEXE. All Rights Reserved.
# Verse without UEFN and without a full engine build - a wrapper over VersePlayground (https://github.com/Naotsun19B/VersePlayground).
# VersePlayground fetches only the parts of UE6-main that Verse needs (sparse checkout, ~10 GB) and builds verse.exe.
#   verse_playground.ps1                                   # status: playground, verse.exe, versions, prerequisites
#   verse_playground.ps1 -Install -WhatIf                  # what install would do, nothing is changed
#   verse_playground.ps1 -Install [-Version <name>] [-Pull] [-InstallExtension Yes] [-InstallBuildTools Yes]
#   verse_playground.ps1 -New MyProgram                    # <playground>\Programs\MyProgram\MyProgram.verse with Main
#   verse_playground.ps1 -Run <file.verse> [-ArgumentList a,b] [-InputText "Alice"] [-TimeoutSec 60]
[CmdletBinding()]
param(
    # playground folder (the VersePlayground clone); default: the remembered one, else %USERPROFILE%\VersePlayground
    [string]$Path,
    [switch]$Install,
    [string]$New,
    [string]$Run,
    # install: Versions\<name> or the start of a commit hash; default - the newest verified version
    [string]$Version,
    # install: engine checkout folder (Setup's default is <playground>\UnrealEngine)
    [string]$InstallDir,
    # install: optional engine patches, comma-separated, or none; default - the ones chosen last time, else none
    [string]$Patches,
    # install: let Setup add a missing Windows SDK / MSVC toolchain via the Visual Studio Installer (admin prompt)
    [ValidateSet('Yes', 'No')][string]$InstallBuildTools = 'No',
    # install: install the Verse Playground VS Code extension
    [ValidateSet('Yes', 'No')][string]$InstallExtension = 'No',
    [string]$GitDependenciesCache,
    [int]$MaxParallelActions = 0,
    # install: git pull the playground repo before Setup; -Ref checks out a tag/commit of it instead
    [switch]$Pull,
    [string]$Ref,
    # new: folder for the program (default <playground>\Programs)
    [string]$Dir,
    # run: arguments passed to Main in Args, text sent to standard input (InputLine), time limit
    [string[]]$ArgumentList = @(),
    [string]$InputText,
    [int]$TimeoutSec = 60,
    [switch]$WhatIf
)

$ErrorActionPreference = 'Stop'
$Warnings = New-Object System.Collections.ArrayList
$RepoUrl = 'https://github.com/Naotsun19B/VersePlayground'
$EngineRepoUrl = 'https://github.com/EpicGames/UnrealEngine.git'
$StateFile = Join-Path $env:LOCALAPPDATA 'devops_ue\verse_playground.txt'
$RequiredFreeGB = 10

# --- step timing (same block in every devops_ue skill script) ---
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
trap { Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red; Write-Timing 'total (FAILED)'; exit 1 }
function Add-Warning([string]$Text) { [void]$Warnings.Add($Text); Write-Host "WARNING: $Text" -ForegroundColor Yellow }
function Write-Check([string]$State, [string]$Name, [string]$Text) {
    $color = @{ ok = 'Green'; '!!' = 'Yellow'; XX = 'Red'; '--' = 'DarkGray' }[$State]
    Write-Host ('  [{0}] {1,-22} {2}' -f $State, $Name, $Text) -ForegroundColor $color
}

# Runs a process with a time limit; returns exit code (or $null on timeout), stdout and stderr.
function Invoke-Timed([string]$File, [string[]]$Arguments, [int]$Seconds, [string]$Stdin, [hashtable]$Env = @{}, [string]$WorkDir) {
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = $File
    $psi.Arguments = (($Arguments | ForEach-Object {
                if ($_ -eq '') { '""' } elseif ($_ -match '[\s"]') { '"' + ($_ -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"' } else { $_ }
            }) -join ' ')
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardInput = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [Text.Encoding]::UTF8
    if ($WorkDir) { $psi.WorkingDirectory = $WorkDir }
    foreach ($k in $Env.Keys) { $psi.EnvironmentVariables[$k] = $Env[$k] }
    # .NET Framework writes the preamble of Console.InputEncoding into a redirected stdin as soon as the process
    # starts, so a UTF-8 console would send a BOM first: switch to UTF-8 without BOM for the start.
    $oldIn = $null
    try { $oldIn = [Console]::InputEncoding; [Console]::InputEncoding = New-Object Text.UTF8Encoding $false } catch {}
    try { $p = [Diagnostics.Process]::Start($psi) }
    finally { if ($oldIn) { try { [Console]::InputEncoding = $oldIn } catch {} } }
    $out = $p.StandardOutput.ReadToEndAsync()
    $err = $p.StandardError.ReadToEndAsync()
    if ($Stdin) {
        # raw UTF-8 bytes: the StreamWriter of StandardInput would start with a BOM under a UTF-8 console encoding
        $bytes = (New-Object Text.UTF8Encoding $false).GetBytes($Stdin.Replace("`r`n", "`n") + "`n")
        $p.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
        $p.StandardInput.BaseStream.Flush()
    }
    $p.StandardInput.Close()
    if (-not $p.WaitForExit($Seconds * 1000)) {
        # the whole tree: a child that inherited the pipes would keep the output reads waiting
        & taskkill.exe /T /F /PID $p.Id 2>$null | Out-Null
        $p.WaitForExit(5000) | Out-Null
        $o = if ($out.Wait(5000)) { $out.Result } else { '' }
        $e = if ($err.Wait(1000)) { $err.Result } else { '' }
        return [pscustomobject]@{ ExitCode = $null; Out = $o; Err = $e }
    }
    $p.WaitForExit()
    return [pscustomobject]@{ ExitCode = $p.ExitCode; Out = $out.Result; Err = $err.Result }
}

function Get-PlaygroundPath {
    if ($Path) { return [IO.Path]::GetFullPath($Path) }
    if (Test-Path -LiteralPath $StateFile) {
        $saved = (Get-Content -LiteralPath $StateFile -TotalCount 1).Trim()
        if ($saved) { return $saved }
    }
    return Join-Path $env:USERPROFILE 'VersePlayground'
}
function Save-PlaygroundPath([string]$P) {
    New-Item -ItemType Directory -Force -Path (Split-Path $StateFile) | Out-Null
    [IO.File]::WriteAllText($StateFile, $P + "`n")
}
# Programs\ (user code) and Saved\ (setup logs) are ours: keep them out of the clone's git status and pulls.
function Set-LocalExcludes([string]$P) {
    $f = Join-Path $P '.git\info\exclude'
    if (-not (Test-Path -LiteralPath (Split-Path $f))) { return }
    $lines = @(if (Test-Path -LiteralPath $f) { Get-Content -LiteralPath $f })
    $add = @('/Programs/', '/Saved/', '/Scripts/Setup.devops_ue.ps1') | Where-Object { $lines -notcontains $_ }
    if ($add) { Add-Content -LiteralPath $f -Value (@('# devops_ue ue-verse-playground') + $add) -Encoding ASCII }
}
function Test-Playground([string]$P) { (Test-Path -LiteralPath (Join-Path $P 'Scripts\Setup.ps1')) -and (Test-Path -LiteralPath (Join-Path $P 'Versions')) }
function Read-LocalState([string]$P) {
    $f = Join-Path $P 'VersePlayground.local.json'
    if (-not (Test-Path -LiteralPath $f)) { return $null }
    try { return Get-Content -LiteralPath $f -Raw | ConvertFrom-Json } catch { Add-Warning "$f could not be read: $($_.Exception.Message)"; return $null }
}
function Get-VersePath([string]$P) {
    $state = Read-LocalState $P
    if ($state -and $state.versePath -and (Test-Path -LiteralPath $state.versePath)) { return $state.versePath }
    $default = Join-Path $P 'UnrealEngine\Engine\Binaries\Win64\verse.exe'
    if (Test-Path -LiteralPath $default) { return $default }
    return $null
}
function Get-EngineVersions([string]$P) {
    $list = foreach ($d in Get-ChildItem -LiteralPath (Join-Path $P 'Versions') -Directory -ErrorAction SilentlyContinue) {
        $j = Join-Path $d.FullName 'version.json'
        if (-not (Test-Path -LiteralPath $j)) { continue }
        $i = Get-Content -LiteralPath $j -Raw | ConvertFrom-Json
        [pscustomobject]@{
            Name       = $d.Name
            Commit     = $i.commit
            CommitDate = [datetimeoffset]$i.commitDate
            Verified   = [bool]$i.verified
            Patches    = $(if ($i.PSObject.Properties['patches']) { @($i.patches) } else { @() })
            DownloadMB = $(if ($i.PSObject.Properties['estimatedGitDependenciesDownloadMB']) { $i.estimatedGitDependenciesDownloadMB } else { $null })
            Sdk        = $(if ($i.PSObject.Properties['windowsSdk']) { $i.windowsSdk.minVersion } else { $null })
            Msvc       = $(if ($i.PSObject.Properties['visualCpp']) { $i.visualCpp } else { $null })
            Notes      = $(if ($i.PSObject.Properties['notes']) { $i.notes } else { '' })
        }
    }
    return @($list | Sort-Object CommitDate -Descending)
}
function Select-Version([object[]]$Versions) {
    if ($Version) {
        $m = @($Versions | Where-Object { $_.Name -eq $Version -or $_.Commit.StartsWith($Version, [StringComparison]::OrdinalIgnoreCase) })
        if ($m.Count -ne 1) { throw "-Version '$Version' matched $($m.Count) versions. Use a folder name from Versions\: $(($Versions.Name) -join ', ')" }
        return $m[0]
    }
    $v = $Versions | Where-Object Verified | Select-Object -First 1
    if (-not $v) { throw 'No verified version in Versions\ - pass -Version explicitly.' }
    return $v
}

# MSVC toolsets / Windows SDKs on this machine (Setup checks the exact rules itself; this is the overview).
function Get-MsvcToolsets {
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (-not (Test-Path -LiteralPath $vswhere)) { return @() }
    $vs = @(& $vswhere -all -products * -format json -utf8 | Out-String | ConvertFrom-Json)
    foreach ($i in $vs) {
        $msvc = Join-Path $i.installationPath 'VC\Tools\MSVC'
        foreach ($t in Get-ChildItem -LiteralPath $msvc -Directory -ErrorAction SilentlyContinue) {
            $tv = $null
            if ([version]::TryParse($t.Name, [ref]$tv)) { [pscustomobject]@{ VS = $i.displayName; VSVersion = $i.installationVersion; Toolset = $tv } }
        }
    }
}
# SDKs under a KitsRoot10 (with um\Windows.h, as Setup.ps1 checks). Setup reads only the 64-bit registry view.
function Get-WindowsSdks([string]$Key) {
    $root = (Get-ItemProperty $Key -ErrorAction SilentlyContinue).KitsRoot10
    if (-not $root) { return @() }
    Get-ChildItem -LiteralPath (Join-Path $root 'Include') -Directory -ErrorAction SilentlyContinue |
        Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'um\Windows.h') } |
        ForEach-Object { $v = $null; if ([version]::TryParse($_.Name, [ref]$v)) { $v } } | Sort-Object -Descending
}
$SdkKey64 = 'HKLM:\SOFTWARE\Microsoft\Windows Kits\Installed Roots'
$SdkKey32 = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows Kits\Installed Roots'

# Setup.ps1 finds the Windows SDK only through the 64-bit KitsRoot10; on some machines that one points to a folder
# without Include (App Certification Kit leftovers) while the SDK is registered in WOW6432Node - UnrealBuildTool
# checks both and builds fine, only Setup's pre-check stops. So Setup runs from a copy next to it
# (Scripts\Setup.devops_ue.ps1, the same folder for $PSScriptRoot) with an override that reads both registry views.
# The clone's own files stay untouched, so git pull keeps working. Returns the script to run.
function New-PatchedSetup([string]$P) {
    $orig = Join-Path $P 'Scripts\Setup.ps1'
    $copy = Join-Path $P 'Scripts\Setup.devops_ue.ps1'
    $text = [IO.File]::ReadAllText($orig)
    $marker = [regex]::Match($text, '(?m)^Test-Prerequisites\s*$')   # the first top-level call: all functions are defined above it
    if (-not $marker.Success -or $text -notmatch 'function Get-InstalledWindowsSdkVersions') {
        Add-Warning 'Setup.ps1 changed upstream - running it unpatched (the SDK check reads only the 64-bit KitsRoot10).'
        return $orig
    }
    $override = @'
# --- devops_ue ue-verse-playground: the Windows SDK from both registry views (64-bit and WOW6432Node) ---
function Get-InstalledWindowsSdkVersions {
    $versions = foreach ($key in @('HKLM:\SOFTWARE\Microsoft\Windows Kits\Installed Roots',
            'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows Kits\Installed Roots')) {
        $windowsKits = Get-ItemProperty -Path $key -Name KitsRoot10 -ErrorAction SilentlyContinue
        if ($null -eq $windowsKits) { continue }
        $includeDir = Join-Path $windowsKits.KitsRoot10 'Include'
        if (-not (Test-Path -LiteralPath $includeDir)) { continue }
        foreach ($folder in Get-ChildItem -LiteralPath $includeDir -Directory) {
            $sdkVersion = $null
            if ([version]::TryParse($folder.Name, [ref] $sdkVersion) -and
                (Test-Path -LiteralPath (Join-Path $folder.FullName 'um\Windows.h'))) { $sdkVersion }
        }
    }
    return @($versions | Sort-Object -Unique)
}
# --- end devops_ue ---

'@
    $patched = $text.Insert($marker.Index, $override.Replace("`r`n", "`n").Replace("`n", "`r`n"))
    [IO.File]::WriteAllText($copy, $patched, (New-Object Text.UTF8Encoding $true))   # BOM: Windows PowerShell 5.1 reads it as UTF-8
    return $copy
}

$Playground = Get-PlaygroundPath

# =============================================================================================
if ($New) {
    Write-Step "New Verse program '$New'"
    if ($New -notmatch '^[A-Za-z_][A-Za-z0-9_]*$') { throw "'$New' is not a valid folder/identifier name (letters, digits, _; not starting with a digit)." }
    $parent = if ($Dir) { [IO.Path]::GetFullPath($Dir) } else { Join-Path $Playground 'Programs' }
    if ([IO.Path]::GetPathRoot($parent) -eq $parent) { throw 'Do not put a program directly in a drive root - pick a folder.' }
    $folder = Join-Path $parent $New
    $file = Join-Path $folder "$New.verse"
    if (Test-Path -LiteralPath $folder) { throw "$folder already exists - one program per folder." }
    if (-not $Dir -and -not (Test-Playground $Playground)) { Add-Warning "no playground at $Playground yet - the folder is created anyway, install the playground to run it." }
    $code = @"
# $New - a Verse program for VersePlayground. Every .verse file in this folder is compiled together; Main is the entry point.
# Run: verse.exe $New.verse [arguments]   (or Ctrl+F5 / F5 in VS Code with the Verse Playground extension)

Main(Args:[]string, Env:[string]string)<suspends>:void =
    # Args[0] is the script path; the arguments after it follow.
    if (Name := Args[1]):
        Print("Hello, {Name}!")
    else:
        Print("Hello from $New!")
"@
    if ($WhatIf) { Write-Host "would create $file"; Write-Timing; exit 0 }
    New-Item -ItemType Directory -Force -Path $folder | Out-Null
    [IO.File]::WriteAllText($file, $code.Replace("`r`n", "`n") + "`n", (New-Object Text.UTF8Encoding $false))
    if (-not $Dir) { Set-LocalExcludes $Playground }
    Write-Host "created $file"
    if (-not (Get-VersePath $Playground)) { Add-Warning 'verse.exe is not built yet - run -Install first.' }
    Write-Timing
    exit 0
}

# =============================================================================================
if ($Run) {
    Write-Step 'Run Verse'
    $file = [IO.Path]::GetFullPath($Run)
    if (-not (Test-Path -LiteralPath $file)) { throw "$file not found." }
    if ([IO.Path]::GetExtension($file) -ne '.verse') { Add-Warning "$file is not a .verse file." }
    $verse = Get-VersePath $Playground
    if (-not $verse) { throw "verse.exe not found under $Playground (pass -Path or run -Install)." }
    $folder = Split-Path $file
    $count = @(Get-ChildItem -LiteralPath $folder -Filter *.verse -File).Count
    # powershell -File passes "a,b" as one string, not an array - split on commas either way
    $ArgumentList = @($ArgumentList | ForEach-Object { $_ -split ',' } | Where-Object { $_ -ne '' })
    Write-Host "verse.exe : $verse"
    Write-Host "program   : $folder ($count .verse file(s) compiled together)"
    if ($ArgumentList.Count) { Write-Host "arguments : $($ArgumentList -join ' ')" }
    $r = Invoke-Timed $verse (@($file) + $ArgumentList) $TimeoutSec $InputText @{} $folder
    Write-FinalStep 'Output'
    if ($r.Out) { Write-Host $r.Out.TrimEnd() }
    if ($r.Err.Trim()) { Write-Host '--- stderr ---' -ForegroundColor DarkGray; Write-Host $r.Err.TrimEnd() }
    $all = "$($r.Out)`n$($r.Err)"
    $errors = @([regex]::Matches($all, '(?m)^.*Verse compiler error V\d+.*$') | ForEach-Object { $_.Value.Trim() })
    $warns = @([regex]::Matches($all, '(?m)^.*Verse compiler warning V\d+.*$') | ForEach-Object { $_.Value.Trim() })
    Write-FinalStep 'Result'
    if ($null -eq $r.ExitCode) { Add-Warning "stopped after $TimeoutSec s (endless loop, Sleep or waiting for input? use -TimeoutSec / -InputText)." }
    else { Write-Host "exit code: $($r.ExitCode)" }
    Write-Host "compile errors: $($errors.Count), warnings: $($warns.Count)"
    $errors | Select-Object -First 20 | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }
    if ($all -match '@editable|/Fortnite\.com|/UnrealEngine\.com') { Add-Warning 'UEFN/Fortnite APIs (/Fortnite.com, /UnrealEngine.com, @editable) are not available in the playground.' }
    Write-Timing $(if ($r.ExitCode -eq 0 -and -not $errors.Count) { 'total' } else { 'total (FAILED)' })
    if ($null -eq $r.ExitCode) { exit 124 }
    exit $(if ($errors.Count -and $r.ExitCode -eq 0) { 1 } else { $r.ExitCode })
}

# =============================================================================================
# status (default) and the checks before install
Write-Step 'Playground'
$haveRepo = Test-Playground $Playground
$versions = @()
$state = $null
$versePath = $null
if ($haveRepo) {
    $head = (& git -C $Playground log -1 --format='%h %cs %s' 2>$null)
    Write-Check ok 'repository' "$Playground  ($head)"
    $versions = Get-EngineVersions $Playground
    $state = Read-LocalState $Playground
    $versePath = Get-VersePath $Playground
    if ($versePath) {
        $vi = Get-Item -LiteralPath $versePath
        Write-Check ok 'verse.exe' "$versePath  (built $($vi.LastWriteTime.ToString('yyyy-MM-dd HH:mm')))"
    } else { Write-Check XX 'verse.exe' 'not built - run -Install' }
    if ($state) {
        Write-Check ok 'engine version' "$($state.version)  patches: $(@($state.patches) -join ', ')"
        $newest = $versions | Where-Object Verified | Select-Object -First 1
        if ($newest -and $newest.Name -ne $state.version) { Write-Check '!!' 'newer version' "$($newest.Name) is the newest verified - -Install switches to it" }
    }
    $progs = @(Get-ChildItem -LiteralPath (Join-Path $Playground 'Programs') -Directory -ErrorAction SilentlyContinue).Name
    $samples = @(Get-ChildItem -LiteralPath (Join-Path $Playground 'Samples') -Directory -ErrorAction SilentlyContinue).Name
    Write-Check ok 'samples' ($samples -join ', ')
    Write-Check $(if ($progs) { 'ok' } else { '--' }) 'your programs' $(if ($progs) { "Programs\: $($progs -join ', ')" } else { 'none (-New <Name>)' })
} else {
    Write-Check '--' 'repository' "not cloned at $Playground (-Install clones $RepoUrl)"
}

Write-Step 'Prerequisites'
$blockers = New-Object System.Collections.ArrayList
$git = Get-Command git -ErrorAction SilentlyContinue
if ($git) {
    $gv = ((& git --version) -replace '^git version ([0-9]+\.[0-9]+(\.[0-9]+)?).*$', '$1')
    if ([version]$gv -ge [version]'2.27') { Write-Check ok 'git' $gv } else { Write-Check XX 'git' "$gv - 2.27+ needed (winget upgrade Git.Git)"; [void]$blockers.Add('git') }
} else { Write-Check XX 'git' 'not found (winget install Git.Git)'; [void]$blockers.Add('git') }

if ($git) {
    # access to EpicGames/UnrealEngine: never prompt here (GCM_INTERACTIVE=never) - the real install signs in with a browser
    $r = Invoke-Timed $git.Source @('ls-remote', '--heads', $EngineRepoUrl, 'release') 40 $null @{ GIT_TERMINAL_PROMPT = '0'; GCM_INTERACTIVE = 'never' }
    if ($r.ExitCode -eq 0 -and $r.Out -match 'refs/heads/release') { Write-Check ok 'UE GitHub access' 'EpicGames/UnrealEngine is visible with the saved git credentials' }
    elseif ($null -eq $r.ExitCode) { Write-Check '!!' 'UE GitHub access' 'no answer in 40 s - check the network' }
    else { Write-Check '!!' 'UE GitHub access' 'not visible without signing in: link GitHub to the Epic account (unrealengine.com/ue-on-github); Setup asks git to sign in on the first fetch' }
}

$sel = $null
if ($versions.Count) { try { $sel = Select-Version $versions } catch { Add-Warning $_.Exception.Message } }
$toolsets = @(Get-MsvcToolsets)
$sdks = @(Get-WindowsSdks $SdkKey64)
$sdks32 = @(Get-WindowsSdks $SdkKey32)
$vs2026 = @($toolsets | Where-Object { ([version]$_.VSVersion).Major -ge 18 })
if ($vs2026) { Write-Check ok 'Visual Studio 2026' (($vs2026 | Select-Object -ExpandProperty VS -Unique) -join ', ') }
else { Write-Check '!!' 'Visual Studio 2026' 'not found - Setup offers VS 2026 Build Tools (-InstallBuildTools Yes, admin prompt)' }
if ($sel -and $sel.Msvc) {
    $min = [version]$sel.Msvc.minVersion; $max = [version]$sel.Msvc.maxVersionExclusive
    $fit = @($toolsets | Where-Object { $_.Toolset -ge $min -and $_.Toolset -lt $max })
    if ($fit) { Write-Check ok 'MSVC toolset' "$(($fit.Toolset | Sort-Object -Descending | Select-Object -First 1)) (needs $min .. <$max)" }
    else { Write-Check '!!' 'MSVC toolset' "needs $min .. <$max, found: $(if ($toolsets) { ($toolsets.Toolset | Sort-Object -Unique) -join ', ' } else { 'none' }) - -InstallBuildTools Yes adds it" }
}
if ($sel -and $sel.Sdk) {
    $okSdk = @($sdks | Where-Object { $_ -ge [version]$sel.Sdk })
    $okSdk32 = @($sdks32 | Where-Object { $_ -ge [version]$sel.Sdk })
    if ($okSdk) { Write-Check ok 'Windows SDK' "$($okSdk[0]) (needs $($sel.Sdk)+)" }
    elseif ($okSdk32) {
        # installed, but the 64-bit KitsRoot10 points to another folder: handled by the patched Setup copy
        $r64 = (Get-ItemProperty $SdkKey64 -ErrorAction SilentlyContinue).KitsRoot10
        Write-Check ok 'Windows SDK' "$($okSdk32[0]) (registered only in WOW6432Node; the 64-bit KitsRoot10 is '$r64' - Setup runs from a patched copy that reads both)"
    }
    else { Write-Check '!!' 'Windows SDK' "needs $($sel.Sdk)+, found: $(if ($sdks) { $sdks -join ', ' } else { 'none' }) - -InstallBuildTools Yes adds it" }
}

$target = if ($InstallDir) { [IO.Path]::GetFullPath($InstallDir) } else { Join-Path $Playground 'UnrealEngine' }
$drive = [IO.Path]::GetPathRoot($target)
$free = (New-Object IO.DriveInfo $drive).AvailableFreeSpace / 1GB
$already = Test-Path -LiteralPath (Join-Path $target '.git')
if ($free -ge $RequiredFreeGB -or $already) { Write-Check ok 'disk' ('{0:N0} GB free on {1}{2}' -f $free, $drive, $(if ($already) { ' (checkout exists, re-run needs less)' } else { " (~$RequiredFreeGB GB needed)" })) }
else { Write-Check XX 'disk' ('{0:N0} GB free on {1}, ~{2} GB needed - pick another -Path / -InstallDir' -f $free, $drive, $RequiredFreeGB); [void]$blockers.Add('disk') }
# write access: the nearest existing folder of the playground and the engine dir (Program Files needs admin)
function Test-Writable([string]$Dir) {
    $d = $Dir
    while ($d -and -not (Test-Path -LiteralPath $d)) { $d = Split-Path $d }
    if (-not $d) { return $false }
    $probe = Join-Path $d ('.devops_ue_write_test_' + [guid]::NewGuid().ToString('N'))
    try {
        # the folder exists: a file must be writable in it; it does not: a subfolder must be creatable in the
        # nearest existing parent (a drive root like C:\ allows folders but not files for normal users)
        if ($d -eq $Dir) { [IO.File]::WriteAllText($probe, ''); Remove-Item -LiteralPath $probe -Force }
        else { [void][IO.Directory]::CreateDirectory($probe); [IO.Directory]::Delete($probe) }
        return $true
    } catch { return $false }
}
foreach ($w in @($Playground, $target) | Select-Object -Unique) {
    if (Test-Writable $w) { Write-Check ok 'write access' $w }
    else {
        $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
        Write-Check XX 'write access' "$w - no write permission$(if (-not $admin) { ' (not elevated)' }) - pick another folder (Program Files and similar need admin)"
        [void]$blockers.Add("write access to $w")
    }
}
$ram = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB)
Write-Check $(if ($ram -ge 16) { 'ok' } else { '!!' }) 'memory' "$ram GB$(if ($ram -lt 16) { ' (16+ recommended, the build runs fewer compile jobs)' })"
$code = Get-Command code -ErrorAction SilentlyContinue
if ($code) {
    $ext = (& $code.Source --list-extensions 2>$null) -contains 'naotsun19b.verse-playground'
    Write-Check $(if ($ext) { 'ok' } else { '--' }) 'VS Code extension' $(if ($ext) { 'Verse Playground installed' } else { 'not installed (-InstallExtension Yes)' })
} else { Write-Check '--' 'VS Code' 'not found - optional (run/debug/breakpoints in the editor)' }

if (-not $haveRepo) {
    # options for the agent's "where to install" question; the script itself never asks
    Write-Step 'Install location (ask the user)'
    Write-Host "  $(if ($Path) { 'chosen     ' } else { 'default    ' }): $Playground"
    foreach ($d in [IO.DriveInfo]::GetDrives() | Where-Object { $_.IsReady -and $_.DriveType -eq 'Fixed' } | Sort-Object AvailableFreeSpace -Descending) {
        $gb = $d.AvailableFreeSpace / 1GB
        Write-Host ('  {0}  {1,6:N0} GB free  {2}  -Path {0}VersePlayground' -f $d.Name, $gb, $(if ($gb -ge $RequiredFreeGB) { 'ok  ' } else { 'FULL' }))
    }
}

if ($versions.Count) {
    Write-Step 'Engine versions'
    foreach ($v in $versions) {
        $mark = if ($state -and $state.version -eq $v.Name) { '*' } elseif ($sel -and $sel.Name -eq $v.Name) { '>' } else { ' ' }
        Write-Host ('  {0} {1,-24} {2:yyyy-MM-dd}  {3,-12} patches: {4}' -f $mark, $v.Name, $v.CommitDate, $(if ($v.Verified) { 'verified' } else { 'NOT verified' }), ($v.Patches -join ', '))
    }
    Write-Host '  (* installed, > chosen for install)' -ForegroundColor DarkGray
}

if (-not $Install) {
    if ($haveRepo -and -not $Path) { Save-PlaygroundPath $Playground }
    Write-Timing
    exit 0
}

# =============================================================================================
Write-Step 'Install plan'
$exists = Test-Path -LiteralPath $Playground
if ($exists -and -not $haveRepo -and @(Get-ChildItem -LiteralPath $Playground -Force).Count) { throw "$Playground exists and is not a VersePlayground clone - pick another -Path." }
Write-Host "  playground : $Playground $(if ($haveRepo) { '(exists' + $(if ($Pull) { ', git pull' } elseif ($Ref) { ", checkout $Ref" } else { '' }) + ')' } else { "(clone $RepoUrl$(if ($Ref) { " @ $Ref" }))" })"
Write-Host "  engine     : $target"
if ($sel) { Write-Host "  version    : $($sel.Name) $(if (-not $sel.Verified) { '(NOT verified)' })  ~230 MB git + ~$($sel.DownloadMB) MB binary dependencies, then the verse.exe build (several minutes)" }
else { Write-Host "  version    : $(if ($Version) { $Version } else { 'newest verified' }) (decided after clone)" }
Write-Host "  patches    : required by the version + optional: $(if ($Patches) { $Patches } elseif ($state -and @($state.optionalPatches).Count) { @($state.optionalPatches) -join ',' } else { 'none' })"
Write-Host "  build tools: $InstallBuildTools   VS Code extension: $InstallExtension"
Write-Host "  third-party: $RepoUrl Scripts\Setup.ps1 runs (MIT); the engine is fetched with your own GitHub access (UE EULA)"
if ($blockers.Count) { Write-Host "  BLOCKED    : fix first: $($blockers -join ', ')" -ForegroundColor Red }
if ($WhatIf) { Write-Host ''; Write-Host 'WhatIf: nothing changed.' -ForegroundColor Yellow; Write-Timing; exit 0 }
if ($blockers.Count) { throw "fix first: $($blockers -join ', ')" }

if (-not $haveRepo) {
    Write-Step "Cloning $RepoUrl"
    & git clone $RepoUrl $Playground
    if ($LASTEXITCODE -ne 0) { throw "git clone failed ($LASTEXITCODE)" }
} elseif ($Pull) {
    Write-Step 'Updating the playground repository'
    & git -C $Playground pull --ff-only
    if ($LASTEXITCODE -ne 0) { throw "git pull failed ($LASTEXITCODE) - local changes in $Playground?" }
}
if ($Ref) {
    & git -C $Playground fetch --tags origin
    & git -C $Playground checkout --quiet $Ref
    if ($LASTEXITCODE -ne 0) { throw "git checkout $Ref failed" }
}
& git -C $Playground log -1 --format='  playground at %h %cs %s'
Save-PlaygroundPath $Playground
Set-LocalExcludes $Playground

$versions = Get-EngineVersions $Playground
$sel = Select-Version $versions
$state = Read-LocalState $Playground
if (-not $Patches) { $Patches = if ($state -and @($state.optionalPatches).Count) { @($state.optionalPatches) -join ',' } else { 'none' } }

Write-Step "Setup.ps1 ($($sel.Name)) - fetch, binary dependencies, patches, verse.exe build"
$log = Join-Path $Playground ('Saved\setup_{0:yyyyMMdd_HHmmss}.log' -f (Get-Date))
New-Item -ItemType Directory -Force -Path (Split-Path $log) | Out-Null
$setupScript = New-PatchedSetup $Playground
Write-Host "script: $setupScript"
$setupArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $setupScript,
    '-Version', $sel.Name, '-InstallBuildTools', $InstallBuildTools, '-InstallExtension', $InstallExtension, '-Patches', $Patches)
if ($InstallDir) { $setupArgs += @('-InstallDir', $target) }
if ($GitDependenciesCache) { $setupArgs += @('-GitDependenciesCache', $GitDependenciesCache) }
if ($MaxParallelActions -gt 0) { $setupArgs += @('-MaxParallelActions', "$MaxParallelActions") }
Write-Host "log: $log"
$ErrorActionPreference = 'Continue'
& powershell.exe @setupArgs 2>&1 | ForEach-Object { "$_" } | Tee-Object -FilePath $log
$setupExit = $LASTEXITCODE
$ErrorActionPreference = 'Stop'
if ($setupExit -ne 0) {
    $text = Get-Content -LiteralPath $log -Raw
    if ($text -match 'Repository not found|Authentication failed|could not read Username|403') { Add-Warning 'GitHub refused the engine repository: sign in with the account linked to Epic Games (unrealengine.com/ue-on-github) and re-run.' }
    if ($text -match 'Windows SDK|MSVC toolchain') { Add-Warning 'build tools are missing - re-run with -InstallBuildTools Yes (Visual Studio Installer, admin prompt, VS must be closed).' }
    if ($text -match 'verse\.exe is running') { Add-Warning 'verse.exe is running (VS Code extension?) - close VS Code or stop verse.exe and re-run.' }
    throw "Setup.ps1 failed with exit code $setupExit - see $log"
}

Write-FinalStep 'Result'
$versePath = Get-VersePath $Playground
Write-Host "verse.exe : $versePath"
Write-Host "version   : $($sel.Name)"
Write-Host "run       : `"$versePath`" <file.verse> [arguments]"
Write-Host "new       : verse_playground.ps1 -New MyProgram   (then -Run <playground>\Programs\MyProgram\MyProgram.verse)"
if ($Warnings.Count) { Write-Host ''; $Warnings | ForEach-Object { Write-Host "WARNING: $_" -ForegroundColor Yellow } }
Write-Timing
