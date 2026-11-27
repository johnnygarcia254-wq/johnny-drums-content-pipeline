# Acceptance test 1A: one real iRig recording

Status: **not run.** It needs a Mac build (see the README) and the owner's choice of clip. The
clip's exact path has not been given yet. Do not search other recordings for one.

## Before starting

- Owner: name one existing iRig take, with its file name, location, duration and how it was
  recorded (camera app, iRig model, mono or stereo, if known).
- Record its SHA-256 before importing. On Windows:
  `Get-FileHash -Algorithm SHA256 "<path>"`. On a Mac: `shasum -a 256 "<path>"`.
- Keep the clip private. Do not upload it to any service, and do not copy it into the wiki or
  `Raw/`.

## Procedure

1. Import the clip (Photos or Files). Write down the duration, sample rate and channel count the
   app shows.
2. With **Bypass processing on**, export, then press **Measure sync**. Record the start offset,
   end offset, drift and correlations. This measures the pipeline itself.
3. Turn bypass off and set a normal drum sound. Listen in *Processed* and *Original* near the
   start and near the end. Check that hits line up with the sticks on screen and that switching
   modes never plays both copies.
4. Export, then press **Measure sync**. Record the same values, plus the latency the app says it
   compensated.
5. Confirm the app shows **Original unchanged (SHA-256 match)**. If the source file is still
   reachable, recompute its hash and compare it with the hash recorded before import.
6. Watch the exported file in another player (Photos, QuickTime). Check by eye and ear near the
   first and last few hits.

## What to report

| Item | Value |
|---|---|
| Clip (name, duration, rate, channels) | |
| Device and iOS version (simulator or iPhone model) | |
| Bypass export: start / end offset, drift, r | |
| Processed export: start / end offset, drift, r, compensated latency | |
| Video start / duration delta | |
| Original hash unchanged? | |
| By-eye/ear observation at start and end | |
| Anything that failed, with the exact message | |

Uncertainty to state with the numbers: the cross-correlation resolution (well under one sample
on clean material, worse for heavily processed audio or windows with few hits); the
reliability flag; and that the method assumes the original recording was itself in sync.

## Proposed tolerance (proposal only, not agreed)

As a starting point for discussion: a reliable offset within **±1 ms** at both the start and the
end, and drift within **±1 ms**, for the bypass export. One millisecond is about 48 samples at
48 kHz, well under one video frame (33 ms at 30 fps). The owner decides the real tolerance, or it
comes from evidence such as the smallest offset that can be heard against the picture.

---
2026-11-27 — Claude (Claude Code), owner-authorized: created this acceptance procedure for milestone 1A.
