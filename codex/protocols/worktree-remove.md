---
description: Remove a git worktree safely - check for uncommitted and unpushed work first, then prune the registry
argument-hint: [name] (omit to list)
---

Remove a git worktree. Input: $ARGUMENTS = [name]. Never rm -rf a worktree
directory: that leaves a stale entry in git worktree list and the branch
stays checked out, so the next git worktree add for it fails.

1. LIST. git worktree list. With no name given, show the list and stop.
2. SAFETY CHECK, always, inside the worktree: git status --short, then
   git log --oneline @{u}.. (no upstream means nothing is pushed).
   Uncommitted changes, unpushed commits or no upstream: stop, report
   exactly what would be lost, and ask. Do not decide this yourself.
3. REMOVE, from the main checkout: git worktree remove <path>. Use --force
   only after the user confirmed the loss, every time.
4. PRUNE AND VERIFY: git worktree prune, then git worktree list.
5. THE BRANCH stays. Ask before git branch -d <branch>; use -D only if the
   user confirms the unmerged work is expendable. A branch with an open PR
   is left alone; say so.

A directory under <repo>-worktrees/ that git worktree list does not show is
a leftover directory or an old clone. Report it and let the user decide.
