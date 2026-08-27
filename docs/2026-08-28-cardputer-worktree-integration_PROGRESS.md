# Cardputer Worktree Integration and Cleanup Progress

## 2026-08-28 00:04 SGT

- Current work: Audit all ten registered worktrees before integrating their
  deliverables into `main` and reclaiming their checkout/build space.
- Expected result: Every authored commit is either an ancestor of `main` or is
  proven patch-equivalent to content already on `main`; generated or local-only
  files are classified before any worktree is removed.
- Result: Achieved. Eight branch tips are ancestors of `main`. Commit `920e31a`
  on `fix/setup-agent-guidance-1.2.2` is patch-equivalent to `f7985d2` on
  `main`, including an identical test blob. Detached merge `2b5af7a` has the
  same tree as `920e31a` and therefore contains no unique file content. The
  three non-clean worktrees contain only generated directories or a local
  deletion of an obsolete 1.2.1 checksum file; no authored source change is
  pending.
- Next step: Run the focused and repository-wide non-release tests on current
  `main`, normalize the three dirty worktrees, remove all ten through
  `git worktree remove`, prune metadata, and verify disk and Git state.

## 2026-08-28 00:08 SGT

- Current work: Verified the already-integrated `main`, normalized the three
  non-clean worktrees, and removed all ten registered worktrees through Git.
- Expected result: Focused and repository-wide tests pass from `main`; no
  authored change is discarded; Git retains all branch refs while the ten
  checkout directories are released.
- Result: Achieved. The installer regression passed 1/1, the full Python suite
  passed 308/308, Web assets matched, Node tests passed 7/7, and a fresh host
  build passed 42/42 CTest cases. The first host configure attempt exposed a
  stale `build/product-host` cache referencing removed Homebrew OpenSSL 3.6.1;
  a clean build correctly found OpenSSL 3.6.3, so no source change was needed.
  Generated `firmware/build-g0`, `.venv`, and `firmware/managed_components`
  content was removed, the detached worktree's tracked checksum deletion was
  restored, and all ten worktrees were clean before removal. `.worktrees`
  decreased from 10,957,652 KiB to 0 KiB, all local branch refs remain, and
  `git fsck --no-dangling` reported no integrity error. APFS still reports
  about 11 GiB available because local Time Machine snapshots continue to
  reference the deleted blocks.
- Next step: Commit the two owned documentation files, attempt to push `main`,
  and report the remote-authentication boundary separately from the completed
  local integration and cleanup.

## 2026-08-28 00:09 SGT

- Current work: Attempted to publish the documentation-only cleanup commit to
  the configured GitHub repository.
- Expected result: Push the final `main` documentation commit without changing
  remote configuration or credential state.
- Result: Partial. The local commit succeeded, but SSH push failed with
  `Permission denied (publickey)` and the single HTTPS fallback had no stored
  non-interactive username/token. Per the two-attempt bound, no further retry
  or credential mutation was performed. Public HTTPS readback confirms remote
  `main` remains `802c683`, which already contains all functional worktree
  content; only this cleanup audit commit is local-only.
- Next step: After GitHub authentication is restored, run
  `git push origin main` from this repository. No merge, test, worktree, or
  space-cleanup action needs to be repeated.
