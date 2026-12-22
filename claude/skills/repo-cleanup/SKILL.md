---
name: repo-cleanup
description: Use when finished git worktrees or local/remote branches have piled up in one repo or across all repos, when `git branch --merged` misses squash-merged branches, or when someone asks to clean up, prune or tidy branches or worktrees — including short Korean asks like "브랜치 정리", "워크트리 정리", "레포 정리", "레포들 cleanup", "머지된 거 지워줘". Not for tidying code, files or a README.
---

# Repo cleanup

`scripts/cleanup.py` decides by commit, not by name or PR state: a branch is SAFE only when everything on it is already in a base branch or in a merged PR. Let it decide; don't rebuild the list by hand with `git branch` and `gh`.

## Steps

1. **Scan** (deletes no branch or worktree; it does run `git fetch --prune`):
   ```bash
   python3 <skill>/scripts/cleanup.py --all      # every repo in ~/git; no flag = this repo; or pass paths
   ```
2. **Report** the SAFE counts per repo, and every REVIEW line with its reason.
3. **Apply** when the user asked for the cleanup itself. If they only asked what is there, stop at the report.
   ```bash
   python3 <skill>/scripts/cleanup.py --all --apply            # SAFE worktrees and local branches
   python3 <skill>/scripts/cleanup.py --all --apply --remote   # also SAFE branches on origin
   ```
   Use the same repos as the scan. `--apply` checks everything again and deletes only what the last scan listed as SAFE and still is. If the scan lists SAFE remote branches, ask before adding `--remote`: that deletes on GitHub. Leave something out with `--skip 'GLOB'`.
4. **Finish** with the deleted counts, any `FAILED` line, the log path, and the REVIEW list as questions.

## Verdicts

| Verdict | Meaning | What to do |
|---|---|---|
| SAFE | The work is in a base branch or a merged PR; a worktree is also clean and idle | `--apply` deletes it |
| REVIEW | Deleting could lose something: commits with no merged PR, a PR closed unmerged, uncommitted or ignored files, a possibly fresh worktree, a remote branch that may be long-lived | Ask the user, one line each |
| KEEP | Protected, has an open PR, or in use by a session or process | Leave it |

A REVIEW item is deleted only when the user names it. That holds even when you find evidence that its work landed elsewhere: give them the evidence and let them choose. A quick look for that evidence (the PR's closing comment, `git log` on the base) is worth it when there are only a few items.

Then delete just that one. First run `git update-ref refs/repo-cleanup/$(date +%F)/<sha> <sha>` so its commits survive `git gc`, and put the SHA in your answer because the script's log won't have it. Delete with `orca worktree rm --worktree path:/full/path` through the `orca-cli` skill (`git worktree remove` where Orca isn't used), `git branch -D <name>`, `git push origin --delete <name>`.

## Undo

The script logs each deletion with its SHA to `~/.local/state/repo-cleanup/deleted.tsv` and holds the commit under `refs/repo-cleanup/` for at least 30 days. Restore with `git branch <name> <sha>`. Files in a removed worktree can't be restored, which is why one with uncommitted files is never SAFE.

## Common problems

- **An editor started elsewhere** with a file open in a worktree is not detected; only processes running in the folder are.
- **`no PR data from gh`**: open PRs are unknown, so nothing is SAFE. Fix `gh auth status` and scan again.
- **`changed since the scan`**: someone is working there. Leave it.
- **`were not in the last scan`**: they became SAFE after your report. Scan again and report them first.
- **Worktree stuck in REVIEW as `not known to Orca`**: it was made outside Orca. Show the path and ask.
