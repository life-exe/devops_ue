---
name: ue-verse-playground
description: Try Verse (UE6) without UEFN and without building the whole engine - installs VersePlayground (github.com/Naotsun19B/VersePlayground), which fetches only the parts of UE6-main that Verse needs and builds verse.exe; checks the prerequisites (GitHub access to EpicGames/UnrealEngine, VS 2026 MSVC toolset, Windows SDK, disk), creates Verse programs and runs them with arguments/stdin, reporting compile errors; optional VS Code extension for run/debug with breakpoints. Use when asked to install, set up, update or use a Verse playground, to run or test Verse code, or to learn Verse outside UEFN.
---

# Verse playground (verse.exe without UEFN)

```
powershell -NoProfile -ExecutionPolicy Bypass -File "<skill dir>/scripts/verse_playground.ps1" [-Path <playground>]
powershell -NoProfile -ExecutionPolicy Bypass -File "<skill dir>/scripts/verse_playground.ps1" -Install -WhatIf [-Path <playground>] [-Version <name>]
powershell -NoProfile -ExecutionPolicy Bypass -File "<skill dir>/scripts/verse_playground.ps1" -Install [-Path <playground>] [-Version <name>] [-Pull | -Ref <commit>] [-InstallBuildTools Yes] [-InstallExtension Yes] [-Patches a,b|none] [-InstallDir <engine dir>] [-GitDependenciesCache <dir>]
powershell -NoProfile -ExecutionPolicy Bypass -File "<skill dir>/scripts/verse_playground.ps1" -New <Name> [-Dir <folder>]
powershell -NoProfile -ExecutionPolicy Bypass -File "<skill dir>/scripts/verse_playground.ps1" -Run <file.verse> [-ArgumentList a,b] [-InputText "line1`nline2"] [-TimeoutSec 60]
```

Talk to the user in their language. VersePlayground is a third-party MIT project (Naotsun); its `Scripts\Setup.ps1`
does the real work, this skill wraps it non-interactively and adds checks, program scaffolding and runs.
The playground folder is remembered in `%LOCALAPPDATA%\devops_ue\verse_playground.txt` (default
`%USERPROFILE%\VersePlayground`), so `-Path` is needed only the first time or to use another clone.

What it is / is not - say this before installing:
* Verse standard library (`/Verse.org/Verse`), `Print`, `InputLine`, `LoadTextFile`/`SaveTextFile`, `Sleep` and
  `GetSimulationElapsedTime` (`/Verse.org/Simulation`) work. **No UEFN/Fortnite APIs** (`/Fortnite.com`,
  `/UnrealEngine.com`), `@editable` fails at runtime - UEFN tutorial code often won't run as is.
* Not related to the user's UE5 project: a separate folder, a separate (sparse) UE6-main checkout.

## Install

1. Run the status (no flags) and show it as a short table. Blockers:
   * `UE GitHub access` not ok: the GitHub account must be linked to the Epic account (unrealengine.com/ue-on-github).
     On the first fetch Git Credential Manager opens a **browser sign-in** - warn the user to watch for it.
   * `Windows SDK ... registered only in WOW6432Node` is not a blocker: Setup.ps1 itself reads only the 64-bit
     `KitsRoot10`, so the skill always runs it from a patched copy `Scripts\Setup.devops_ue.ps1` (reads both
     registry views; the clone's files stay untouched, the copy is in `.git\info\exclude`). No registry change needed.
   * MSVC toolset / Windows SDK `[!!]`: Setup can add them via the Visual Studio Installer - ask the user, then
     pass `-InstallBuildTools Yes` (UAC prompt, Visual Studio must be closed). Otherwise `No` (default) and Setup stops
     with the manual steps.
   * disk: ~10 GB on the playground drive; ask where to put it if C: is tight (`-Path D:\VersePlayground`).
   * `write access [XX]`: the folder is not writable (typically `Program Files` without admin) - ask for another
     folder; don't elevate on your own.
2. **Ask the user before `-WhatIf` - required, never skip, never decide for them** (the script itself asks nothing;
   it takes flags). One question block (AskUserQuestion when available):
   * **Install folder** (~10 GB): options from the status block `Install location`: the default
     (`%USERPROFILE%\VersePlayground`) and the drive with the most free space (`-Path <X>:\VersePlayground`);
     the user may type another folder. Skip only when the playground is already cloned (it is reused) or the user
     already named a folder.
   * **VS Code extension** - only when VS Code is found: `-InstallExtension Yes` gives run/debug with breakpoints,
     errors while typing, hover/F12; `No` - can be added later.
   * **Build tools** - only when MSVC toolset / Windows SDK is `[!!]`: `-InstallBuildTools Yes` (Visual Studio
     Installer, UAC prompt, VS closed) or `No` (Setup stops with the manual steps).
   Version: the newest verified one by default; list others only if the user asks.
3. `-Install -WhatIf` with the answers, show the plan, get a "yes".
4. `-Install ...` - **run it in the background**: ~230 MB git + ~1 GB binary dependencies + a several-minute build.
   Setup ends by running `Samples\HelloWorld` (`Hello, World!`) and the editor-request check. The log is
   `<playground>\Saved\setup_*.log`; on failure read it and give the cause (the script adds hints: GitHub refused,
   build tools, verse.exe locked by VS Code).
5. Re-running `-Install` switches the checkout to the chosen version and rebuilds; `-Pull` first updates the
   playground repo (new versions appear in `Versions\`). Status marks a newer verified version.

## Writing and running Verse

* One program = one folder: every `.verse` file directly in it compiles together (no subfolders), `Main` is the entry:
  `Main(Args:[]string, Env:[string]string)<suspends>:void =`. Two `Main`s in a folder = duplicate definition.
* `-New <Name>` creates `<playground>\Programs\<Name>\<Name>.verse` (Programs\ and Saved\ are added to the clone's
  `.git\info\exclude`). Programs inside the playground are found by the VS Code extension automatically.
* `-Run <file>`: runs the folder with `Args` (`-ArgumentList`; `Args[0]` is the script path), sends `-InputText` to
  stdin for `InputLine`, stops after `-TimeoutSec` (exit 124 - `Sleep` loops, endless loops, waiting for input).
  Compile errors look like `file(line,col,line,col): Verse compiler error V3506: ...` - fix the code and run again.
* Samples to show or learn from: `<playground>\Samples\` (HelloWorld, Greeting, FailureContext, Concurrency, Modules,
  Random, Timers).
* Debugging (breakpoints, step, locals) is in VS Code with the extension: open the playground folder, F5 / Ctrl+F5.
  Disable the UEFN Verse extension for that workspace, or errors show twice.

## Report

Status: the check table; install: version, verse.exe path, HelloWorld output, warnings, the `Time:` block and the
next step (`-New`, VS Code). Run: the program output, exit code, compile errors with file/line.
