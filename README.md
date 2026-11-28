# Johnny Drums Content Pipeline (Drum Reels App)

An iPhone app for turning a recorded drum performance into a reel. The full requirements and
roadmap are in the canonical wiki note,
[johnny-drums-content-pipeline](../../wiki/entities/johnny-drums-content-pipeline.md). This folder
holds the app source. Ecosystem rules are in the root [AGENTS.md](../../AGENTS.md).

## Current state: milestone 1A, installed on the owner's iPhone

**Update 2026-11-27:** the app now builds in the cloud (14/14 core tests) and version 0.2 is
sideloaded on the owner's iPhone, where import and processing work. The real iRig acceptance
test is still to do. See [Chosen route](#chosen-route-no-mac-free-apple-id-owner-decision-2026-11-27)
and [Status of checks](#status-of-checks). The two paragraphs below are the original note.

**Written:** the source for the first working slice. It imports a drum video, keeps the original
unchanged, extracts the embedded iRig mic audio, processes the whole kit (level, EQ, compressor,
reverb), lets you bypass processing and compare Original and Processed against the picture,
exports a new video with the processed audio replacing the original audio, and measures sync at
the start and end of the export.

**Not yet done:** compiling it. This was written on Windows with no Mac, Xcode or Swift
toolchain available, so the Swift code has **not been compiled, run in a simulator or run on an
iPhone**. Expect a short round of compile fixes on the first Xcode build. See
[Status of checks](#status-of-checks).

## Layout

| Path | What it is |
|---|---|
| `DrumReelsCore/` | Swift package with the media pipeline and its XCTest suite. Builds for iOS 17+ and macOS 14+. |
| `DrumReelsCore/Sources/DrumReelsCore/` | `ProjectStore` (import, preservation, SHA-256), `AudioExtractor`, `OfflineRenderer`, `PreviewBuilder`, `VideoExporter`, `SyncAnalyzer`, `ProcessingSettings` |
| `DrumReelsCore/Tests/DrumReelsCoreTests/` | Synthetic-movie fixture factory plus pipeline and unit tests |
| `App/DrumReels/` | SwiftUI app: one screen with Import, Listen, Kit controls and Export sections |
| `tools/` | Python checks that run without Apple tooling (sync-method reference and a Swift bracket lint) |
| `project.yml` | XcodeGen spec, used by the cloud build to generate the Xcode project |
| `.github/workflows/build.yml` | Cloud Mac build: unsigned `.ipa` plus the core tests |
| `.gitignore` | Keeps build output and any media or recordings out of the repo |
| `docs/ARCHITECTURE.md` | How the pipeline keeps the original, the timing and the sync |
| `docs/ACCEPTANCE_TEST.md` | The real iRig clip procedure and how to report the result |

## Chosen route: no Mac, free Apple ID (owner decision, 2026-11-27)

There is no Mac available, and the owner chose a free Apple ID over the $99/year Developer
Program. The app is built in the cloud and signed and installed from this Windows PC. Each step
below that involves an account, an install or a push needs the owner's OK first. Steps 1–6 were
done on 2026-11-27 with the owner's OK.

| Step | Where | Status |
|---|---|---|
| 1. Put this folder in a GitHub repo and push it | GitHub (owner's account) | Done 2026-11-27: public repo `johnnygarcia254-wq/johnny-drums-content-pipeline` |
| 2. Start **Build and test** from the repo's Actions tab | GitHub-hosted Mac (`.github/workflows/build.yml`) | Run #4 (commit 549606b): all steps passed; 14/14 core tests. (Run #1 crashed in a test helper; run #3 failed to compile; both fixed.) |
| 3. Download the `DrumReels-unsigned-ipa` artifact and check its SHA-256 against the `.sha256` file | This PC | Done for runs #2 and #4; hashes matched. |
| 4. Install Apple's iTunes and iCloud for Windows (from apple.com, not the Microsoft Store) and one sideloading tool (Sideloadly from sideloadly.io, or AltServer from altstore.io) | This PC | Done: iTunes 12.13.12.3 (with Apple Mobile Device Support 20.0.1.47), iCloud 7.21.0.23, AltServer 1.8.04. |
| 5. Sign and install with a **secondary** Apple ID. The owner types the password into the tool; Claude never enters it. | This PC and the iPhone | Done with AltStore. The `.ipa` goes to the phone through Google Drive, then Files › Share › AltStore. Version 0.2 installed. |
| 6. On the iPhone: turn on Settings › Privacy & Security › Developer Mode, and trust the developer profile under Settings › General › VPN & Device Management | iPhone | Done |
| 7. Run `docs/ACCEPTANCE_TEST.md` with one iRig clip | iPhone | Not done |

AltStore needs the app's `Info.plist` to carry a version; `project.yml` sets `MARKETING_VERSION`
and `CURRENT_PROJECT_VERSION`. Raise them for each new build you install.

What the workflow does: it generates the Xcode project from `project.yml`, builds an unsigned
iPhone app, packages `DrumReels-unsigned.ipa` with its SHA-256, then runs the `DrumReelsCore`
tests on macOS. It only runs when started by hand, to save Mac minutes. Private repos have a
limited monthly allowance, and Mac minutes use it up about 10× faster than Linux minutes. Check
your GitHub plan's billing settings. A public repo avoids the limit but publishes the code.

Free Apple ID limits:
- The app's signature lasts 7 days. Refresh it from this PC each week; AltStore can refresh
  over Wi-Fi while AltServer runs.
- At most 3 sideloaded apps at once.
- Export anything you want to keep before the signature expires.

Possible first-run risk: the synthetic test video is H.264-encoded on the cloud Mac. If the
virtual machine has no video encoder, those tests fail for that reason, not because of the app.
The log will show it.

## Build on a Mac (alternative, if one becomes available)

You need a Mac with Xcode 15 or later (iOS 17 SDK). Nothing in this project needs extra
packages or downloads.

### 1. Run the pipeline tests on the Mac (no iPhone needed)

```sh
cd "Johnny_Drums_Content_Pipeline/DrumReelsCore"
swift test
```

These tests build a short synthetic drum video (flashing frames and clicks at known times) and
run the whole pipeline on it. To run them in the iOS Simulator instead, open the `DrumReelsCore`
folder in Xcode and use Product › Test with an iPhone simulator selected.

### 2. Create the app project (manual steps, no installs)

1. In Xcode choose File › New › Project › iOS › App. Name it `DrumReels`, set Interface to SwiftUI,
   Language to Swift, and save it inside this folder.
2. Select the generated `ContentView.swift` and `DrumReelsApp.swift`, press Delete and choose
   **Remove Reference**, so the files stay on disk. The ecosystem's no-delete rule applies: if
   you want them out of the way, move them into a dated `archives/` folder. Then drag the five
   files from `App/DrumReels/` into the target.
3. File › Add Package Dependencies › Add Local…, choose `DrumReelsCore`, and add the library to
   the `DrumReels` target.
4. In the target's Build Settings set **Swift Language Version = Swift 5** and, if Xcode shows
   it, **Default Actor Isolation = nonisolated**. The code was written for Swift 5 mode.
5. Set the iOS deployment target to **17.0**.
6. On the target's Info tab add `Privacy - Photo Library Additions Usage Description`
   (`NSPhotoLibraryAddUsageDescription`), used when you save an export to Photos from the share
   sheet.
7. Under Signing & Capabilities choose your team and a bundle identifier of your own.

If XcodeGen is installed later (this needs your approval), `xcodegen generate` in this folder
makes the same project from `project.yml`.

### 3. Run it

Build and run on an iPhone Simulator first. Simulators can import videos dragged into the
Photos app or the Files app. Installing on a real iPhone is a separate step that needs your
approval and your signing team.

## Using the prototype

1. **Import.** Choose a take from Photos or Files. The app copies it into its own storage, checks
   that the copy's SHA-256 matches the source, and marks the copy read-only. Photos import asks for
   the current version without transcoding.
2. **Listen.** Play the video. *Original | Processed* switches which audio you hear. Only one is
   ever audible, so there is no doubling. *Bypass processing* renders with no effects, which also
   checks the pipeline itself.
3. **Kit controls.** Level, a 3-band EQ (low shelf, mid, high shelf), a compressor and a reverb,
   each with its own on/off switch. Changes re-render after a short pause. The processed preview
   picks up at the same playback position.
4. **Export.** Writes a new MP4 into the project's `exports/` folder. The video is copied without
   re-encoding, and the only audio track is the processed mix (AAC, stereo, source sample rate).
   After the export the app rechecks the original's SHA-256.
5. **Measure sync.** Compares the export's audio with the original's audio near the start and the
   end, and shows the offset at each, the drift, the correlation and a reliability flag.

## Status of checks

| Check | Result |
|---|---|
| Swift source written | Yes: 8 core files, 3 test files, 5 app files, `Package.swift` |
| `python tools/check_swift_structure.py` | Ran on Windows: 17 files, 0 bracket problems. This is a rough lint, **not** a compile. |
| `python -m unittest discover -s tools -p "test_*.py"` | Ran on Windows: 6 tests passed. They check the sync-measurement **method** on synthetic signals, not the Swift code. |
| Swift compilation | **Done in the cloud** (GitHub macOS runner, run #1, 2026-11-27): app and `DrumReelsCore` compiled with only Sendable warnings |
| XCTest suite (`swift test` or simulator) | **Passed on macOS** (cloud run #2, 2026-11-27): 14/14 on synthetic fixtures only. Bypass export sync about 0 ms at start and end (r ≈ 1.00); processed export about −0.003 ms (r ≈ 0.94); measured chain latency 256 frames, matching the units' reported latency. Not run in an iOS simulator or on an iPhone. |
| Simulator validation | **Not done** |
| Real iPhone validation | **Partly done** (2026-11-27, owner-reported): v0.2 imports a drum video and processes it. v0.1 crashed after processing (seek before the player item was ready), fixed in `ProjectModel.swift`. Export and sync measurement on the phone not yet reported. |
| Real iRig acceptance clip | **Not done**; needs the clip path from the owner (see `docs/ACCEPTANCE_TEST.md`) |

## Known limits of this first slice

- Settings changes re-render the whole take offline and swap the preview. There is no live
  real-time processing while you drag a slider.
- The reverb tail is cut at the end of the original audio, so the export has the same length as
  the source audio.
- Only mono or stereo audio at 44.1 or 48 kHz is accepted. A mono source is copied to both
  channels at the same level.
- No limiter. If the processed peak goes above 0 dBFS the app warns you, and the AAC export would
  clip.
- Only the first video and first audio track are used. Timecode and metadata tracks from the
  source are not copied into the export.
- A take is not saved between app launches. Each launch starts from a fresh import.
- The app's own working files (extracted audio, two alternating render files and the exports) stay
  inside the app's storage on the phone. The app does not delete them yet.

---
2026-11-27 — Claude (Claude Code), owner-authorized: created this README with the milestone 1A
source, build/handoff steps and check status.
2026-11-27 — Claude (Claude Code), owner-authorized: added the no-Mac/free-Apple-ID route
(cloud build workflow, sideloading steps and limits) and the new files to the layout table.
2026-11-27 — Claude (Claude Code), owner-approved: updated the route table and check status after the
GitHub push and cloud runs #1 and #2.
2026-11-27 — Claude (Claude Code), owner-approved: marked route steps 2–6 done (run #4, installs,
AltStore install of v0.2), added the version note and the first iPhone result.
