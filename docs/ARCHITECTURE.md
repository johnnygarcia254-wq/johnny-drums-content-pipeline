# Architecture: milestone 1A (whole-kit import, process and export)

Scope: one take in, one reel out, with whole-kit processing only. Later milestones are listed at
the end so this design does not block them. None of them is implemented.

## Data flow

```
Photos / Files
    │  copy (Photos: preferredItemEncoding .current, i.e. no transcoding)
    ▼
ProjectStore ── original/source.mov   read-only (0444), SHA-256 in source.json, never written again
    │
    ├─ AudioExtractor ──► work/extracted-original.caf   Float32 stereo at the source rate,
    │                                                     plus startTime = PTS of the first sample
    ├─ OfflineRenderer ─► work/render-0.caf | render-1.caf   same length, latency compensated
    │
    ├─ PreviewBuilder ──► AVComposition: source video + original audio + processed audio
    │                     AVAudioMix sets exactly one audio track to volume 1 (ListenMode)
    │
    ├─ VideoExporter ───► exports/DrumReel-<time>.mp4
    │                     video samples passthrough (no re-encode, same PTS, same transform)
    │                     + one AAC stereo track from the render, placed at startTime
    │
    └─ SyncAnalyzer ────► start/end offsets, drift, correlation, reliability, video timing deltas
```

## How each requirement is met

| Requirement | Mechanism |
|---|---|
| Preserve the original | Import copies the file, compares the copy's SHA-256 with the source, and sets it read-only. The pipeline only reads it. The hash is checked again after each export and shown in the app. |
| Extract the embedded mic audio | AVAssetReader decodes the first audio track to LPCM. The first buffer's presentation time is recorded, and timestamp gaps are counted (expected 0). |
| Whole-kit level, EQ, compression, reverb | AVAudioEngine in offline manual rendering mode: AVAudioUnitEQ (3 bands), Apple's DynamicsProcessor, then AVAudioUnitReverb, then an exact output gain. |
| Bypass | `processingBypassed` builds a graph with no effects and unity gain. The tests expect the output to match the extracted audio sample for sample. |
| Original/processed comparison without doubling | Both audio tracks are in the preview composition, but `ListenMode.trackVolumes` always gives (1, 0) or (0, 1). The export contains only the processed track. |
| Preview against the picture | AVPlayer plays the composition. The processed track sits at the same source-timeline time as the original audio. |
| Processing latency | Before each render, the identical chain (same units, same order, neutral settings) renders an impulse, and the position of its peak is the chain's delay. That many frames are dropped from the start of the render and the same number of extra frames are pulled at the end. Disabled effects are left out of the graph so they add no delay. The units' self-reported `AUAudioUnit.latency` is kept for comparison. |
| Synchronized export | Video is copied without re-encoding, keeping its timestamps. Audio is written at `startTime + n / sampleRate`. AAC encoder priming is left to AVFoundation, and the sync measurement checks the result. |
| Reversible | Settings are a plain Codable value. Nothing derived ever replaces the original, and each export gets a new file name. |

## Sync measurement method

The reference is the original file's own audio, which is in sync with its picture in the
source. Because the export copies the picture samples unchanged, an audio-against-audio offset
is the audio-to-picture offset. SyncAnalyzer decodes both files through the same reader path
(mono, 48 kHz) and compares a window at the start with one near the end. In each window it
computes the normalized cross-correlation over ±100 ms, refines the peak to a fraction of a
sample with parabolic interpolation, and reports drift as end minus start. Video track
start/duration deltas come from track metadata.

Limits:
- EQ, compression and reverb change the waveform. The Python reference tests measured under one
  sample of bias for an EQ and reverb copy. Exporting once with *Bypass processing* on gives the
  cleanest measurement of the pipeline itself.
- If the true offset is outside the search range, the peak can land *inside* the range and still
  be wrong. The reference tests saw this, with a correlation near 0.005. A measurement is flagged
  unreliable when the correlation is below 0.3 (a **proposal**, not an agreed tolerance) or the
  peak is at the search edge.
- This method assumes the source itself is in sync. It cannot detect a camera-side audio/video
  offset that was already in the original recording.

## API notes checked against Apple documentation (2026-11-27)

Checked via the developer.apple.com documentation JSON:
- `enableManualRenderingMode(_:format:maximumFrameCount:)` and `renderOffline(_:to:)` (iOS 11+).
- `AUAudioUnit.latency` (iOS 9+).
- `AVAudioUnitEQ.globalGain`.
- `kDynamicsProcessorParam_OverallGain`. `MasterGain` is deprecated, so the code uses OverallGain.
- `loadTracks(withMediaType:) async` (iOS 15+).
- PhotosPicker `preferredItemEncoding` with `.current` (iOS 16+).
- `AVAssetWriterInput(mediaType:outputSettings:sourceFormatHint:)`.

Not confirmed from those pages (based on general AVFoundation knowledge; verify on first build):
- The `AVAudioUnitEQFilterType` case names.
- That nil `outputSettings` on the writer input means passthrough.
- `AVAssetTrack.load(.timeRange/.preferredTransform/.formatDescriptions)`.

## Compatibility with later milestones (not implemented)

- **Sample strips and buses.** `KitStripSettings` describes only the original-kit strip. Kick,
  snare, tom-bus and cymbal-bus strips can be added as sibling settings with the same EQ,
  compression and reverb pieces plus delay and the two independent gates. The renderer's chain
  builder already treats each effect as optional, which matches "EQ and samples operate
  independently".
- **Kit Only vs Full Mix.** Kit Only means the main EQ runs before sample blending, which is
  where the EQ sits now. Full Mix would move the main EQ after a sample-blend mixer node. This
  needs a routing option in the graph builder, not a new pipeline.
- **Ten triggers.** Detection would read `extracted-original.caf`, the same sample-accurate
  timeline the render uses, so trigger times line up with the picture through the same
  `startTime`.
- **Backing tracks, two phones, timeline, lyrics.** The preview/export split (an AVComposition
  for preview, a writer for export) leaves room for more lanes. None of these milestones has
  started.

---
2026-11-27 — Claude (Claude Code), owner-authorized: created this architecture note for milestone 1A.
