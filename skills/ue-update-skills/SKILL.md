---
name: ue-update-skills
description: Update devops_ue and the installed devops_ue skills - fetches devops_ue from its remote (fast-forward for a clone, detached checkout for a submodule), shows the incoming commits, reinstalls the skills into every place they are already installed (Claude Code .claude\skills, Codex/OpenCode/Antigravity .agents\skills, Antigravity ~\.gemini\antigravity\skills; user and project) and verifies them with check_skills.ps1. Use when asked to update / upgrade / refresh the skills or devops_ue, when a skill looks outdated, or when check_skills.ps1 / ue-help reports stale copies.
---

# Update devops_ue and the skills

```
powershell -NoProfile -ExecutionPolicy Bypass -File "<skill dir>/scripts/update_skills.ps1" -WhatIf [-ProjectDir "<project>"]
powershell -NoProfile -ExecutionPolicy Bypass -File "<skill dir>/scripts/update_skills.ps1" [-ProjectDir "<project>"] [-Commit] [-NoPull] [-DevopsRoot "<devops_ue>"]
```

The git part (fetch, move devops_ue, `-Commit` of the new devops_ue entry in the project) is done by
`ue-update-devops\scripts\update_devops.ps1`; to update only devops_ue without reinstalling the skills use `ue-update-devops`.

Talk to the user in their language.

1. **Always run `-WhatIf` first.** It fetches (nothing else changes) and shows: the devops_ue folder and the project,
   the branch and the incoming commits, a table of the places where the skills are installed (installed count, new
   skills, `devops_source.txt` of global copies), notes about global copies that point to another devops_ue and
   `ue-*` skills that devops_ue no longer has. Show it briefly and get a "yes".
2. Run without `-WhatIf`. The script moves devops_ue to the remote branch (the submodule's `.gitmodules` branch,
   otherwise the remote default branch), mirrors every skill into each location found (robocopy /MIR; global copies
   get `devops_source.txt`, project copies do not), then runs `check_skills.ps1`.

* devops_ue is found in `<project>\devops_ue`, the current folder, next to the skill, or via `devops_source.txt`
  (global installs); pass `-DevopsRoot` otherwise. `-ProjectDir` defaults to the current folder.
* The script stops (no changes) when devops_ue has local changes or commits that are not on the remote: tell the user,
  do not stash/reset for them. `-NoPull` reinstalls from the current files without git (no network, local edits).
* Only locations that already hold devops_ue skills are updated; to install into a new place use
  `devops_ue\skills\install_skills.bat`. Orphan `ue-*` skills are reported, never deleted - ask before removing them.
* Exit code 1: an error, or `check_skills.ps1` still finds stale copies (show its table).

## Report

The devops_ue commit change (`old -> new`) and the main incoming commits in a few words, where the skills were
reinstalled, the check result, the `Time:` block. When devops_ue is a submodule and moved, the project now has a
modified `devops_ue` entry: ask beforehand whether to commit it (`-Commit`, never pushes). The agent must be **restarted** to load the
updated skills - say so.
