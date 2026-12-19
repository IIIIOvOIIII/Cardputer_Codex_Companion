# Reliability 1.5.0 / 1.5.0l

## 2026-12-20 00:45 HKT

- Current work: R1–R12 in isolated worktree based on 716240e. Budget 45 min, at most five recoveries per failure class and three full release runs. Stop publication on a failed gate. No flashing.
- Expected result: reproducible firmware and matching agents as hardware-pending prereleases.
- Result: Partial. Baseline audit reproduced the original failures. Release repository and write permission verified.
- Next step: implement, replay failures and run full release validation.

## 2026-12-20 00:55 HKT

- Current work: integrate firmware, two Agents, Web and delivery tooling.
- Expected result: targeted behavior tests and full release checks on the new protocol.
- Result: Partial. Real Swift and Go encoded snapshots passed C++ ingestion, including escaped paths, skipped sequence, busy and ACK. The first full gate failed one test matching old JS whitespace. Updated the assertions and added executable UI tests. The next run passed Python, host and sanitizer tests.
- Next step: finish both hardware builds, inspect artifacts and publish only after offline validation.

## 2026-12-20 00:57 HKT

- Current work: check Flash usage and packaged Web console.
- Expected result: improve on the prior 26,416 bytes of free Launcher application space.
- Result: Partial. The initial 1.5.0l app fit but left only 16,336 bytes. Build-time gzip now packs 44,182 bytes of HTML, scripts and CSS into 12,484 bytes. A decompression test confirms the full Web source is present.
- Next step: rebuild and rerun all release checks, including the cross-language regression.

## 2026-12-20 01:02 HKT

- Current work: finish R1–R12 offline validation for the two hardware-pending candidates.
- Expected result: clean release gate, independent checks of deliverable binaries, no device writes.
- Result: Achieved. Final run passed Python (325 before packaging, 41 audio and installer checks, 37 package checks with overlap), C++ (42 normal and 42 sanitizer), Node (9), Swift release and independent debug runs, Go and race checks, dual ESP builds, signatures, package and privacy checks. Final Launcher app uses 1,592,832 of 1,638,400 bytes. Factory DIRAM headroom is 130,081 bytes. The independent HIL build includes USB controls while the public images contain neither controls nor per-key log markers. The release audit reported zero findings. No device connected.
- Next step: publish v1.5.0 and v1.5.0l as prereleases from this branch. Await hardware validation following VALIDATION_150.md before stable promotion.

## 2026-12-20 01:03 HKT

- Current work: close the offline optimization and prerelease phase.
- Expected result: both prereleases downloadable from commit 1c960f8 without changing the stable channel.
- Result: Achieved. GitHub v1.5.0 has eight files and v1.5.0l has three. All 11 sizes and SHA-256 digests matched before and after publication. Anonymous downloads of all four firmware files matched byte for byte. The stable release remained v1.3.5. No device was accessed or flashed.
- Next step: wait for a connected Cardputer and confirm the layout and backup before performing the hardware checklist in docs/VALIDATION_150.md.
