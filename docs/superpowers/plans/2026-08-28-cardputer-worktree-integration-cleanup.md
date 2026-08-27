# Cardputer Worktree Integration and Cleanup Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Prove that every deliverable in the ten Cardputer worktrees is already integrated into `main`, verify the integrated tree, and reclaim the worktree space without losing authored work.

**Architecture:** Treat Git ancestry and patch identity as the integration source of truth. Avoid duplicate merge commits when a branch is already an ancestor or its only commit is patch-equivalent to a commit on `main`; clean only classified generated content, then use Git's registered worktree removal path and verify both repository integrity and disk recovery.

**Tech Stack:** Git worktrees, Python 3.11 with uv/pytest, CMake/CTest host tests, Node test runner, repository release-verification scripts.

**Spec:** User-approved worktree integration and cleanup request from 2026-08-28, with evidence recorded in `docs/2026-08-28-cardputer-worktree-integration_PROGRESS.md`.

## Global Constraints

- Preserve all authored commits, tracked source, release history, and the current `main` tree.
- Do not create a duplicate merge commit for a branch already integrated by ancestry or patch equivalence.
- Do not remove a registered worktree until its Git status is clean.
- Treat `firmware/build-g0`, `.venv`, and `firmware/managed_components` as generated only after checking their contents and repository contract.
- Restore the detached worktree's local deletion of `dist/1.2.1-SHA256SUMS` before removal.
- Keep the current release at 1.3.5; do not rebuild, republish, tag, or deploy a release as part of space cleanup.
- Push only the final `main` documentation commit; if authentication remains unavailable, report local and remote states separately.

---

### Task 1: Freeze Integration Evidence

**Files:**
- Modify: `docs/2026-08-28-cardputer-worktree-integration_PROGRESS.md`

**Interfaces:**
- Consumes: The ten registered paths from `git worktree list --porcelain`.
- Produces: A durable mapping of each tip to `main` by ancestry or patch identity.

- [x] **Step 1: Record branch ancestry counts**

Run `git rev-list --left-right --count main...<tip>` for every worktree tip and record tips with zero commits ahead of `main` as already integrated.

- [x] **Step 2: Prove the remaining branch is patch-equivalent**

Run `git cherry -v main fix/setup-agent-guidance-1.2.2` and require the output to start with `- 920e31a`, then compare `main:tools/product/tests/test_root_installer_ip_prompt.py` with the same blob at `920e31a` using `git rev-parse`.

- [x] **Step 3: Prove the detached merge contains no unique tree content**

Run `git diff --exit-code 920e31a..2b5af7a` and require exit code 0.

### Task 2: Verify Current Main Before Cleanup

**Files:**
- Test: `tools/product/tests/test_root_installer_ip_prompt.py`
- Test: `tools/product/tests/`
- Test: `firmware/test/host/`
- Test: `web/tests/device_api.test.js`

**Interfaces:**
- Consumes: Current `main` at `802c683` plus the already-integrated installer regression test.
- Produces: Test evidence that removing old checkouts does not hide an integration defect.

- [x] **Step 1: Run the installer regression test**

Run `PYTHONPATH=. uv run pytest -q tools/product/tests/test_root_installer_ip_prompt.py` and require PASS.

- [x] **Step 2: Run the Python suite**

Run `PYTHONPATH=. uv run pytest -q` and require PASS, excluding only platform tests that the repository itself excludes through configuration.

- [x] **Step 3: Run host firmware tests**

Run `cmake -S firmware/test/host -B build/product-host`, `cmake --build build/product-host -j`, and `ctest --test-dir build/product-host --output-on-failure`; require all tests to pass.

- [x] **Step 4: Verify generated Web assets and Node tests**

Run `python3 scripts/build_web_assets.py --check` and `node --test web/tests/device_api.test.js`; require both to pass.

- [x] **Step 5: Verify tracked-tree hygiene**

Run `git diff --check` and `git status --short`; only the two task documentation files may be modified.

### Task 3: Normalize the Three Non-Clean Worktrees

**Files:**
- Delete generated: `.worktrees/g0-dual-action-1.3.4/firmware/build-g0/`
- Restore tracked: `.worktrees/release-main-1.2.2-integration/dist/1.2.1-SHA256SUMS`
- Delete generated: `.worktrees/web-key-result-login-polish/.venv/`
- Delete generated: `.worktrees/web-key-result-login-polish/firmware/managed_components/`

**Interfaces:**
- Consumes: The pre-clean `git status --porcelain` evidence for the three paths.
- Produces: Ten clean worktrees eligible for non-forced Git removal.

- [x] **Step 1: Verify generated-directory signatures**

Inspect the directory roots for CMake/ESP-IDF build metadata, Python virtual-environment metadata, and managed-component lock/build files; reject cleanup if authored source is present.

- [x] **Step 2: Delete only the three approved generated directories**

Delete the exact generated-directory trees without broad globs, then verify each path is absent.

- [x] **Step 3: Restore the detached worktree checksum file**

Run `git -C .worktrees/release-main-1.2.2-integration restore -- dist/1.2.1-SHA256SUMS`.

- [x] **Step 4: Require every worktree to be clean**

Run `git -C <worktree> status --porcelain` for all ten paths and require empty output.

### Task 4: Remove Registered Worktrees and Verify Repository Integrity

**Files:**
- Remove registered checkout: `.worktrees/dual-release-1.3.0`
- Remove registered checkout: `.worktrees/feat-cardputer-pet-ui`
- Remove registered checkout: `.worktrees/g0-dual-action-1.3.4`
- Remove registered checkout: `.worktrees/launcher-wifi-recovery-1.3.2`
- Remove registered checkout: `.worktrees/product-firmware`
- Remove registered checkout: `.worktrees/release-main-1.2.2-integration`
- Remove registered checkout: `.worktrees/setup-agent-guidance-1.2.2`
- Remove registered checkout: `.worktrees/setup-guidance-pet-bootstrap-1.3.1`
- Remove registered checkout: `.worktrees/web-key-result-login-polish`
- Remove registered checkout: `.worktrees/web-profile-sparse-persistence`

**Interfaces:**
- Consumes: Ten clean worktree paths and the integration evidence from Task 1.
- Produces: A single remaining main worktree with all local branches and commits preserved.

- [x] **Step 1: Remove each worktree through Git**

Run `git worktree remove <exact-path>` once for each registered path without `--force`.

- [x] **Step 2: Prune stale worktree metadata**

Run `git worktree prune --verbose` and require no live stale path to remain.

- [x] **Step 3: Verify refs and object integrity**

Run `git worktree list --porcelain`, `git branch --list`, and `git fsck --no-dangling`; require only the main worktree and no integrity errors.

### Task 5: Close Documentation, Commit, Push, and Measure Space

**Files:**
- Modify: `docs/2026-08-28-cardputer-worktree-integration_PROGRESS.md`
- Modify: `docs/superpowers/plans/2026-08-28-cardputer-worktree-integration-cleanup.md`

**Interfaces:**
- Consumes: Test results, final Git worktree state, and APFS free-space measurements.
- Produces: One auditable documentation commit and a precise local/remote handoff.

- [x] **Step 1: Record final results**

Append the test results, removed paths, logical worktree size, actual APFS free-space change, and any snapshot-retention limitation to the progress document.

- [x] **Step 2: Mark this plan complete**

Change every executed checkbox in this plan from `[ ]` to `[x]` and keep any unexecuted gate explicitly unchecked with its reason in the progress document.

- [x] **Step 3: Commit only owned documentation**

Run `git add docs/2026-08-28-cardputer-worktree-integration_PROGRESS.md docs/superpowers/plans/2026-08-28-cardputer-worktree-integration-cleanup.md`, verify `git diff --cached --check`, and commit with `docs: record worktree integration cleanup`.

- [ ] **Step 4: Push main**

Run `git push origin main`. If SSH authentication fails, do not alter credentials or remote configuration; record the local commit and confirm the public remote `main` SHA independently over HTTPS.

Status: Not completed. SSH failed with `Permission denied (publickey)` and the
single non-interactive HTTPS fallback had no stored username/token. Remote
`main` was independently read as `802c683`; no third attempt is allowed in
this task.

- [x] **Step 5: Measure the final boundary**

Run `df -h /System/Volumes/Data`, measure the remaining `.worktrees` path, and list local Time Machine snapshots. Report logical deletion separately from physically reclaimed APFS space.
