---
name: ue-update-devops
description: Update the devops_ue repository of a project (usually its git submodule) from the remote - fetch, show the incoming commits and what they change (skills, devops_data templates, scripts), move devops_ue to the remote branch or a chosen tag/commit, update the docs submodules, optionally commit the new devops_ue commit in the project, and tell whether the installed skills are now stale. Use when asked to update / pull / bump devops_ue or its submodule, or to get the latest devops_ue scripts. To also reinstall the skills in one go use ue-update-skills.
---

# Update devops_ue (the submodule)

```
powershell -NoProfile -ExecutionPolicy Bypass -File "<skill dir>/scripts/update_devops.ps1" -WhatIf [-ProjectDir "<project>"] [-Ref <branch|tag|commit>]
powershell -NoProfile -ExecutionPolicy Bypass -File "<skill dir>/scripts/update_devops.ps1" [-ProjectDir "<project>"] [-Ref <branch|tag|commit>] [-Commit]
```

Talk to the user in their language.

1. **Always run `-WhatIf` first.** It fetches (nothing moves) and shows: where devops_ue is (submodule of which
   project or a standalone clone), its current commit, the target, the incoming commits, changed files by folder,
   which skills changed, whether `devops_data` templates changed, and which devops_ue commit the project records.
   Summarize the incoming commits in a few words and get a "yes". Ask whether to commit the new devops_ue in the
   project (`-Commit`) - do not decide for the user.
2. Run without `-WhatIf`. A submodule (detached HEAD) is checked out at the target; a clone on a branch is only
   fast-forwarded. Already initialized docs submodules (Doxygen themes, UE filter) are updated too.

* Target: `-Ref` (a branch, tag or commit of origin), otherwise the submodule's `branch` in `.gitmodules`, otherwise
  the remote default branch.
* The script stops (no changes) on local changes in devops_ue, on commits that are on no remote branch (unpushed work),
  or when a clone on a branch cannot be fast-forwarded: tell the user, do not stash/reset/force for them.
  Moving back (an older tag) is allowed and printed as a NOTE.
* `-Commit` commits only the `devops_ue` entry in the project (`git commit -- devops_ue`, other staged changes are left
  alone), message `Update devops_ue <old> -> <new>`. It never pushes - offer the push separately.
* `devops_data` templates changed: the project's own copies (`devops_data\config.bat` ...) are not touched - mention it
  and offer to compare them.
* At the end `check_skills.ps1` runs: stale installed skills -> offer `/ue-update-skills -NoPull` (reinstalls them from
  this devops_ue). The agent must be restarted to load updated skills.

## Report

`old -> new` commit, the incoming commits in a few words, changed skills, the project commit (made or not), the skills
check result, the `Time:` block.
