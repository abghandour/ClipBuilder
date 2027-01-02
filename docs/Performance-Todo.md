# Performance To-Do

2026-12-18. Status: open. S1, S10, S22 (indexes), D1 (backup), D3 and D14b were done on 2026-12-31 (docs/Improvement-List-Plan.md, item 27). Pick items from here.

This list comes from two Gemini Neon audits, each checked by Claude against
the code. Every item was confirmed by reading the code, but none was
measured. Treat the time figures as estimates.

Raw reports:
- Sources analysis: `build-debug/review/sources-analyze-perf/neon.md` (39 findings)
- Nano page: `build-debug/review/nano-perf/neon.md` (20 findings)

Numbers below (S#, N#) are the finding numbers in those reports.

---

## 1. Sources: analysis actions

Scope: Analyze, podcast analysis, transcription, Run Missing Steps, Redo
Step, request capture.

### Small and safe

- [ ] **S23: Transcript analysis loads every scene in the profile.**
  - `AppStore+Jobs.swift:69` calls `fetchScenes(includeExcluded: true).filter { $0.videoID == video.id }`.
  - Use `fetchScenes(videoID:)`, which `TranscriptionService` already uses.
  - One-line fix.
- [ ] **S19: Undo Re-cut freezes the database on long podcasts.**
  - `restoreTranscriptBackup` (`Database+Transcripts.swift:~410`) calls `TranscriptWordRules.carryingMarks` once per row.
  - Each call rebuilds a dictionary of every word in the transcript, inside the write transaction.
  - Fix: build the marks dictionary once, before the loop.
  - Also: `hasTranscriptBackup` decodes the whole backup just to test for nil. Make it `SELECT 1 … LIMIT 1`.
- [x] **S10: The 5-second AI heartbeat writes the resume checkpoint on every tick.**
  - `callThinningFrames` sends "tagging · 0:05", "0:10" and so on.
  - `AppStore+Analysis.swift:335` compares the full stage string, so every tick JSON-encodes the checkpoint into SQLite.
  - That mutates `analysisCheckpoints` and redraws `AnalyzeView`. Smart Sampling's "mapping section N of M" does the same once per window.
  - Fix: persist the stage only when the part before " · " changes.
- [x] **S1: Cut detection runs before the podcast and resume branch.**
  - `cachedDetectors` (`AppStore+Analysis.swift:301`) runs two full-resolution ffmpeg passes before the code branches on `checkpoint.runID` / `usesPodcastPass`.
  - Podcasts, interviews, talking heads and resumes never read `cuts`.
  - The result is cached by size and mtime, so this costs only on a file's first analyze.
  - Fix: gate on `runID == nil && !SmartSampling.skipsDensePass(type)`.
  - Optional: scale the cuts pass to 320 px. Bump the detector cache version if you do.
- [ ] **S9: Missing-passes runs inserted-footage detection after the exchange segmenter.**
  - In `AppStore+AnalysisMissingPasses.swift`, `.exchanges` awaits `PodcastInserts.find` after `segment()`, even though the two are independent.
  - Fix: start it with `async let` at the top, as the full podcast pass already does.
- [ ] **S12: Two independent speaker passes run one after the other.**
  - `trackSpeakers` (`PodcastAnalysisService.swift:466-504`) awaits `SpeakerEmbedder.windows`, then `VisualSpeechActivity.measure`.
  - Neither reads the other's result.
  - Fix: `async let` both. Watch Neural Engine contention.
- [ ] **S34: Speakers can be re-mapped twice.**
  - When Run Missing Steps has both People and Speaker names, `detectPeople` remaps (with `remapIfNeeded` defaulting to true), then `nameSpeakers` runs `mapSpeakersAgain` again.
  - Fix: pass `remapIfNeeded: false` when `.speakerNames` or `.transcript` is queued.
  - Saves 30 s to 5 min when it triggers.
- [ ] **S29: Inserted-footage detection runs the slower face request and decodes each frame twice.**
  - `PodcastInserts.find` uses `DetectFaceLandmarksRequest` (via `faceSamplesIfRead`) only to read `box.height`, and decodes each JPEG twice (once for brightness, once for faces).
  - Fix: use `DetectFaceRectanglesRequest` there, and decode once.
  - Note: `faceSamplesIfRead` is shared, and the other callers use the aperture.
- [ ] **S4: The fighter-pose cache is rewritten in full after every window.**
  - `FighterTracking.frames` makes a new `Cache` actor per call.
  - `save()` reloads, merges and rewrites the whole JSON (about 20–35 MB by the end of a 20-minute fight) under a static Mutex, once per 12 s window.
  - Fix: keep `known` in memory and save only the new frames, or write one file per chunk.
  - About 30–60 lines. Likely minutes saved on a fight's first scoring.
- [x] **S22: Missing database indexes.**
  - Add `scenes(parent_scene_id)`, `transcript_picks(scene_id)`, `transcript_picks(video_id)`, `fight_outcomes(run_id)`, `videos(path)` and `generated_videos(path)`.
  - Consider `PRAGMA temp_store=MEMORY` and `cache_size`.
  - The `transcripts_set` index is not a problem: it still seeks on `video_id`.
- [ ] **S21: The status bar formats all 1,000 log lines on every update, even when collapsed.**
  - `AppStatusBar` header: `LogActions(lines: lines.map(AppLogDrawer.render))`.
  - Fix: pass `isEmpty` plus a lazy copy closure.
- [ ] **S23b: `fetchVideos` makes extra queries for every video.**
  - `resolvedVideoRecord` calls `activeTranscription` for every video, even when nothing needs resolving.
  - Fix: short-circuit when all `podcast_*` columns are nil.
- [ ] **S32: The source identity index is rewritten on every cache miss.**
  - On a first scan of N files that is N full rewrites (O(N²)).
  - Fix: skip the write when the entry is unchanged, or batch the writes.
  - Hits already return early.
- [ ] **S28a: The Hann window is recomputed inside the inner loop.**
  - `PodcastSpeakerSeparator.embedding` computes `cos(...)` inside the band × offset loops (`PodcastAnalysisService.swift:741`).
  - Fix: precompute the window as a `static let`.

### Medium

- [ ] **S7: `refreshFootageAvailability()` runs inside every `readScenes` and `fetchAnalysisRuns`.**
  - Each call stats every video and generated video. `fetchScenes(.active)` triggers it twice.
  - Cheap on local APFS (about 0.5 s for a 200-video batch). Slow on network or sleeping drives.
  - Fix: refresh once per snapshot or explicit scan. Check the callers that read `sourceAvailable`.
- [x] **S5: Every analyze ends with a 4 fps face-track scan of the whole file.**
  - Done 2027-01-01: the up-front call is gone; whoever needs the faces measures them on demand.
  - Only `ExpressPodcastRenderer` uses it, and that renderer already measures by range on demand.
  - Fix: drop the up-front call, or run it only for podcast types.
  - Cached once per file.
- [ ] **S8: Transcribe, fight scoring and speaker naming launch with no limit.**
  - `runMissingAnalysisSteps` and `transcribe` start one task per video.
  - Fix: add a small semaphore (transcribe 2–3, `scoreFightAction` 1, `nameSpeakers` 1–2).
  - Replace the 100 ms `nameSpeakers` polling loop on the main actor.
- [ ] **S17: The people pass and `analyzeVisual` extract the same 30 frames.**
  - The marker crops and the people/filename prompt blocks are repeated too.
  - `WizardPipeline` also runs the people pass twice per video.
  - Fix: pass the frames through, and add a `runPeoplePass` flag.
- [ ] **S18: `refreshAnalysisComparisons` refreshes every video on any change.**
  - The memo key embeds the global `transcriptCountsVersion` / `videoPeopleVersion`.
  - `analysisRequestPreviews.didSet` clears every key.
  - Each capture refetches people and markers and re-hashes the taste exemplars.
  - Fix: build one shared capture context per batch and use per-video keys.
- [ ] **S20: `AnalyzeView` recomputes `allMissingSteps` keys on every body pass and for every row.**
  - Its `.onChange` handlers compare whole arrays.
  - Fix: use the `*Version` ints, and pass a summary to the rows.
- [ ] **S31: Saving an analysis updates scenes one statement at a time.**
  - After `saveAnalysis`, `analyzeVisual` and `saveExchangeScenes` each issue 4–6 autocommit `setScene*` calls per scene.
  - Fix: one batched update inside a transaction.
- [ ] **S13: Podcast analysis decodes up to 320 midpoint frames for a fallback it rarely uses.**
  - The frames feed `talkers`, which is only needed when there are fewer than 2 tiles or `trackSpeakers` fails.
  - In the full pass this is hidden behind the AI call. In `mapSpeakers` it is not.
  - Fix: decode them only on the fallback path.
- [ ] **S16: `LocalDuplicates` decodes full 4K frames for a 9×8 hash.**
  - It takes 5 per video. `jpegFrame`/`jpegFrames` default to `maxDimension = 0`.
  - Fix: pass 128 px, and skip videos with no dimension or duration partner.
- [ ] **S25: Work runs on the main actor that should not.**
  - `saveExchangeScenes` runs there when called from missing passes.
  - `recutTranscriptBySpeaker` runs `TranscriptSpeakerRecut.plan` there.
  - The `FFmpeg` helpers lack `@concurrent`.
- [ ] **S26: CLI discovery spawns `zsh -lc` for each missing CLI.**
  - `ProcessRunner.locateUncached` spawns it before checking known directories.
  - The 60 s miss TTL makes this repeat every minute during AI sessions.
- [ ] **S27: Portuguese precise word timing reloads the 302 MB aligner model once per file.**
- [ ] **S15: `loadThumbnail` runs unindexed `path` queries on every local load.**
  - It calls `isDriveMedia` before checking the disk cache, on any memory-cache miss.
  - Fix: reorder so the cache check comes first (or add the S22 indexes).

### Large or needs measuring first

- [ ] **S3: Fight scoring decodes each 12 s window about 3 times.**
  - Probes, sheets and tracking each decode at zero tolerance and round-trip every frame through JPEG.
  - The pose model runs 2–3 times on the same frames. That is about 17k decodes per 20-minute fight on the first run.
  - Fix: an `AVAssetReader` helper plus shared poses.
- [ ] **S6: Measure Gaze decodes the whole video once per tile.**
  - It calls single-frame `image(at:)` at 5 fps. That is about 36k decodes for a 1-hour, 2-tile podcast.
  - It only runs from the Measure Gaze button.
- [ ] **S9b: Speaker-map passes are not cached.**
  - Layout, visual speech activity, embedder windows and inserts are all recomputed.
  - So every Map Speakers Again recomputes everything.
- [ ] **S2: Only Suggest Passages caps Claude thinking.**
  - Measure on `.exchanges`, `.proofread` and `.people` before capping anything.
  - Thinking off hurt soundbite ranking.
- [ ] **S8b: Run the stages of one video in parallel during analyze.**
  - Overlap `transcribe` and `SourceFaces`, and analyze a few videos at once.
  - Needs per-video `AIRunCapture`.
- [ ] **S14: The exchange segmenter runs its chunks one at a time.**
  - This is deliberate, to keep provenance order.
  - Proofread chunks are serial too, but they run in a background job.

### Neon got these wrong (do not act)

- S18's "fingerprint twice": the two fingerprint sets in `analyze()` are disjoint.
- S31's `mergeAnalysisRuns` O(N²): it runs in one transaction and uses the run index.
- S32's "unconditional rewrite": a cache hit returns early.
- S1's native-video case: that case is not gated where Neon says.

---

## 2. Nano page (AI Wizard)

### Small and safe

- [ ] **N9: Editing the title throws away the rough cut.**
  - `NanoRoughCut.Key` (`NanoModel.swift:268`, `AppStore+Nano.swift:903`) includes all settings and the headline.
  - The inline rough cut renders no overlays: `nanoMake` passes no `roughCutOverlays`, so `WizardRoughCut.strip` drops overlays and captions, and `options` clears `includeHeadline`.
  - So every title keystroke stops the player and forces a re-render.
  - Fix: key only on what the rough cut draws (clips, B-roll, framing, music and dub choice, filler-word removal).
- [ ] **N3: Opening a video loads every scene in the project.**
  - `AppStore+Nano.swift:152` calls `fetchScenes(projectID:, scope: .active, includeExcluded: true).filter { $0.videoID == video.id }`.
  - Fix: use `fetchScenes(videoID:)` (`Database+Analysis.swift:92`).
- [ ] **N7: The B-roll sheet rebuilds the reel's words on every trim-drag frame.**
  - `NanoBRollSheet.reelWords` is a computed property used twice per body pass, and each use runs `NanoReelTranscript.make` (clips × all lines).
  - `NanoBRollLibrary.item(for:)` allocates `scenes + videos` once for each card shown.
  - Fix: memoize `reelWords` on clips plus the content revision, and give the library ID dictionaries.
- [ ] **N8: The preview builds `WizardOptions` from JSON about 3 times per redraw.**
  - `store.nanoOptions(...)` runs at `NanoPreviewStep.swift:104` (read twice), `:213`, and `NanoReelColumn.swift:417`.
  - That includes every title keystroke.
  - Fix: bind it once per body. Optionally memoize it on the settings.
- [ ] **N10: Step 2 creates every recipe poster at once and never releases them.**
  - `NanoRecipeStep.swift:84` is a plain `VStack`, and `RecipePoster` passes no owner, so the posters are pinned.
  - Switching videos keeps the old posters queued.
  - Fix: use `LazyVStack`, give each view an owner, and release on disappear.
- [ ] **N16.1: Leaving and returning to the page reloads everything.**
  - `NanoWizardView.swift:61-68` puts `pageVisible` in the task ids.
  - Fix: skip the reload when the loaded key is unchanged.
- [ ] **N16.3: A step-1 click can start an `.overlayText` AI call.**
  - It happens through `nanoLoadContent` → `nanoFillOverlayWords`.
  - Decide whether prefetching titles is wanted.
- [ ] **N11: Multi-language Generate re-samples faces for every language.**
  - `WizardPodcastTimeline.swift:39` calls `InterviewFaceSampling.refinedRoster`, which is uncached.
  - Fix: use `InterviewPreviewRosterCache`.

### Medium

- [ ] **N6: Transcript scrolling publishes word frames one word at a time.**
  - `TranscriptQAWordFrames.move` writes each word separately, per visible line per frame, with no coalescing.
  - The panel body re-runs because `anchor` / `spanControls` read `frames`. Lines are `Equatable`, so they are skipped.
  - Fix: coalesce like `place()` does, and split `anchor` / `spanControls` into child views.
  - The Express panel shares this code.
- [ ] **N1: Preview stills render one at a time.**
  - Each render creates a new `WizardPreviewModel`, with a fixed 150 ms sleep (`WizardPreviewModel.swift:432`) and an 80 ms poll (`RecipeSnapshotCache.swift:312`) per still.
  - Background latency only, not a main-thread stall.
- [ ] **N2: Stills are composited at export resolution, then shrunk to 640 px.**
  - Capping the frame size risks text wrap and stroke differences. Compare before and after.
- [ ] **N14: The `OverlayWords.footage` / `infer` turn scans run on the main actor.**
  - The functions are `nonisolated async` without `@concurrent`. Only the CPU scan is on main; the database reads are not.
  - The result is cached by `remember`.
- [ ] **N15: Any running job's progress redraws the Nano bars.**
  - `jobs.running` / `items` are read in `NanoMakeBar`, `NanoRoughCutBar` and `NanoPreviewStill`.
- [ ] **N13: Nano open makes extra queries for every video.**
  - `fetchVideos` calls `activeTranscription` per video (same as S23b), and `transcriptReviewStates` loops per video.
- [ ] **N12: The B-roll sheet's footage handling.**
  - Thumbnail keys use unrounded times. The trim drag seeks at zero tolerance (`NanoBRollSheet.swift:396`). `load()` rebuilds the player even for the same file.
  - Do not switch to `jpegFrames`: it skips the disk cache.
- [ ] **N18: Title translations are read and written on the main actor.**
  - `dub_overlay_texts.json` is small (about 1–5 ms per call). This was already known.
- [ ] **N19, N20: Small items.**
  - `FramingPlanner.composition` is computed twice in `resolveCached`.
  - `nanoSaveDraft` writes once per edit, with no debounce.

### Do not take

- **N5:** Translating dubs in parallel. On-device translation runs first, and the work already overlaps the tag text. The thinking-cap saving is unmeasured.
- **N17:** Removing the second `refreshAllNow` after Generate. It is deliberate: it picks up changes made after the reel finishes.

---

## 3. Google Drive and local storage

Raw report: `build-debug/review/drive-storage-perf/neon.md` (24 findings, D#).
Each item was checked by reading the code. The three bugs at the top were
traced by Claude.

### Bugs (fix first)

- [ ] **D21: Cancelling one Drive fetch kills it for every other caller.**
  - `GoogleDriveTransfers.fetch` (`:261-289`): a second caller joins with a plain `await task.value`. The first caller's cancellation handler runs `abandon` → `stop` → `tasks[id]?.cancel()`.
  - Example: a preview view that disappears cancels a render waiting on the same offloaded file. The render fails with `CancellationError`. A retry resumes from the `.partial` file.
  - `DriveMediaStore.ensure` (`:102-144`, joined via `fetching[...]`) and `DriveMediaStore.download` (`:31-45`, joined via `importing[...]`) have the same shape.
  - Fix: count waiters, and cancel only when the last one leaves.
- [ ] **D8a: Deleting the active profile can bring it back.**
  - `deleteProfile` (`AppStore+Projects.swift:634`) deletes the JSON, then calls `switchProfile`.
  - `switchProfile` first runs `flushPendingProfileSave()`, which calls `saveActiveProfile()` and rewrites the deleted profile's JSON. This happens when a debounced save is pending.
  - Fix: cancel `pendingProfileSave` (or switch first) before deleting.
- [ ] **D8b: Deleting a profile leaves its data behind.**
  - The live DB file is unlinked while it is still open, and the `-wal`/`-shm` files are not removed.
  - Also left behind: the other channel's DB, `profiles_db/<stem>/` (dub takes, voice takes, models), `.cache/*` and `db-backups`.
  - Keeping `Input/` and `Output/` is intended; the dialog says so.
  - Fix: switch first, then delete the DB and its sidecars and the per-profile folders.
- [x] **D14b: The Drive browser shows blank dates.**
  - `GoogleDriveBrowserSheet.swift:188` uses `ISO8601DateFormatter()` without `.withFractionalSeconds`.
  - Drive's `…:00.000Z` timestamps parse to nil. Confirmed by running it.
  - Fix: a shared formatter with fractional seconds.

### Small and safe

- [x] **D3: Drive requests have no retry or backoff for 429, rate-limit 403 and 5xx.**
  - `GoogleDriveClient.send` (`:315-346`) maps them to `.quota` / `.server` and fails the job.
  - Network errors already get a flat 15 s retry loop.
  - Fix: exponential backoff with jitter, honouring `Retry-After`.
- [ ] **D4: A restore hashes the downloaded file twice.**
  - `DriveMediaStore.ensure` runs `ContentHashForDrive.md5(staging)` again, after `client.download` already verified the MD5 (`GoogleDriveClient.swift:151`).
  - That is one extra full read per restore, on the actor, with no cancellation check.
- [x] **D1: No caches are excluded from backup.**
  - Nothing sets `isExcludedFromBackup`.
  - Most caches under `data/.cache` (thumbnails, transcripts, looks, normalized audio and others) have no eviction. Only render segments (2 GiB LRU), recipe snapshots (600 files) and reel detectors are capped.
  - Fix: mark the cache dirs excluded. Add LRU caps (medium).
  - Unverified: whether iCloud "Desktop & Documents" uploads them on this machine.
- [ ] **D10: Drive listings use small pages and ask for every field.**
  - `pageSize=100` with no `fields` mask (`GoogleDriveClient.swift:43`).
  - Fix: `pageSize=1000` plus a fields mask.
  - Also: Asset Sync's random `.import-<UUID>` staging dir defeats the client's `.partial` download resume (`AssetSyncExecutor.swift:75`).
- [ ] **D12: Drive views stat files inside `body`.**
  - `DriveMediaMenu.swift:25,28,131` and `DriveSourceProgress.swift:80` call `fileExists`.
  - This breaks the `FootageAvailability` contract (UI reads never stat). Only Drive-linked rows are affected.
- [ ] **D13: `AssetStore` / `ScreenCropStore` re-render on every refresh.**
  - `publish()` is unconditional (`AssetLibrary.swift:239`, `ScreenCropStore.swift:300`).
  - Fix: add a changed guard, as `OverlayTemplateStore` has.
- [ ] **D15: The auto-upload scan walks hidden folders.**
  - Its enumerator lacks `.skipsHiddenFiles`, so it walks `.drive/`. This costs enumeration time only.
  - It also calls `fetchVideos` 4 times per scan (N+1 per row). That runs on the DB actor.
- [ ] **D17: Some caches read or hash whole files or directories too often.**
  - `FeedPathCache.covering` decodes every `feed-*.json`. Fix: add a fingerprint prefix to the file names.
  - `ReelDetectorCache.key` SHA-256s the whole file on every call. Fix: memo by size and mtime.
  - `storeJSON` evicts (a full listing) on every write.
- [ ] **D20: `NormalizedAudioCache` has no in-flight dedup.**
  - Two concurrent callers each run an ffmpeg decode. The cache handles it safely; it is just wasted work.
- [ ] **D23: `on-device-agreement` reports live in two folders.**
  - `cacheDirectory/on-device-agreement` (3 sites) and `<db parent>/on-device-agreement` (4 sites).
  - Pick one.
- [ ] **D24: Two temp-file problems.**
  - `ManualBuildOutro-<UUID>` is written to the temp dir and referenced by the timeline. It is never cleaned up, and the OS purge can break the clip.
  - There is no startup sweep of the app's temp files.
- [ ] **D22: Re-adding a nested file makes a second copy.**
  - `copyDestination` (`AppStore.swift:2110`) only compares the immediate parent folder, so re-adding a file from a subfolder of `Input/` copies it again.
  - It also uses `resourceValues` (against the project rule).

### Medium / low value

- [ ] **D9: LearnedSync / LearnedModelSync do whole-file reads and hashing on the main actor.**
  - They have no incremental skip, run about F×(D+1) Drive list calls, and never delete old `model-<hash>.json` files.
  - Only the manual Refresh and Publish run them.
- [ ] **D19: Dub, lip-sync and voice take uploads re-list the whole Drive folder for every take.**
  - Their upload checkpoint lives in an ephemeral folder, so an interrupted upload cannot resume.
  - Serial uploads are deliberate.
- [ ] **D14: The Drive browser's subtree walk is sequential and skips `folderCache`.**
  - It is capped at 400 requests.
- [ ] **D2: On-demand reads of an offloaded file download the whole file.**
  - This is by design, and fetches are de-duplicated.
  - Range streaming would be a large, risky change.
- [ ] **D5: `accessToken` reads the credential before checking the token cache.**
  - In release builds that is one Keychain IPC per request; ad-hoc builds use the file store.
  - Minor.

### Wrong or not worth it

- **D3:** "transfers are sequential" (uploads run 2, downloads 3), "downloads can't resume" (a `.partial` file plus checkpoint exists), "checksum on the actor" (it is `@concurrent`).
- **D11:** "rewrites on every call" (a hit returns early).
- **D16:** DubTakeStore runs on an actor with files of about 6 MB, and the re-encode is cached by digest.
- **D17:** "leaked `.pending-*`" (a `defer` removes them; they only leak after a crash).
- **D6 / D7:** these are the same as S15 (thumbnail path queries) and N15 (jobs fan-out) above.
