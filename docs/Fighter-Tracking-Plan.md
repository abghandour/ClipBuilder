# Fighter Tracking Plan: a fight-grade body detector and tracker for scoring, highlights and technique drawings

Date: 2026-12-04. Status: accepted by the user 2026-12-04 with the decisions below. Phase 0 (the trial) passed the gate 2026-12-04 (see Trial results). Phases 1 to 4 implemented by Claude 2026-12-05 (Codex blocked by the network), uncommitted, and checked live in a scratch Debug instance; see Implementation notes. Phase 5 implemented as a measurement pipeline only: its gate is not met, so no classifier ships (see Phase 5 results). No sparring video tested.

## Decisions (user, 2026-12-04)

1. The model is bundled in the app. About 30 to 60 MB more is acceptable, so there is no download on first use.
2. If the trial passes, the fighter model is the default and Apple Vision is the fallback.
3. A manual fighter fix ("Swap fighters") syncs through Team Sync.

## Why

Every fight feature that needs to know where a fighter's body is uses Apple Vision, one still at a time, and it is the weak link:

- The technique trial on 2026-12-01 (`docs/Technique-Analysis-Plan.md`, "Trial results") placed 7 of 32 figures from Vision joints. Vision found one skeleton or none on most strike frames, took the referee for a fighter at 61.61 s and misread a kicking foot at 82.65 s. Placement moved to model pointing (29 of 32), which costs two extra AI calls per moment (`TechniqueFrames.figures`).
- `FightSampling` notes that the body detector loses a fighter in about a third of fight frames and sometimes pairs a fighter with the referee, so distance is only trusted after `minFarRun` (3 s). Every doubtful reading keeps the dense, more expensive 4-stills-a-second rate.
- Nothing ties a skeleton to a person key (`VideoPersonRecord`). Each still is read on its own, so "which one is Ulberg" is answered again on every frame, by the AI's left/right answer or by `StrikeHighlightRules.contenders`.

No ready-made MMA model exists to replace this (searched 2026-12-04: published work is mostly boxing, or person detection only). The fix is general parts that hold up better on fight footage: a stronger person detector and pose model, run as Core ML, plus a tracker that keeps identity across frames.

## Goal

One service that, for a stretch of a fight video, returns tracks: each fighter's box and joints per frame, tied to a person key, with the referee and crowd removed. Today's consumers read from it instead of calling Vision per still.

Not a goal: replacing the AI model that scores exchanges or writes commentary. The tracks give it better timing and positions, nothing more.

## Ground truth (read 2026-12-04)

| Thing | Where |
| --- | --- |
| Joints from one still: Vision `DetectHumanBodyPoseRequest`, 15 joints, 0…1 top-left, `minConfidence` filter, bare-torso share per pose | `StrikeHighlightFinder.poses(_:)`, `bareTorso` |
| The pose type every consumer uses | `StrikeHighlightRules.Pose`, `StrikeHighlightRules.Joint` (nose, neck, root, shoulders, elbows, wrists, hips, knees, ankles) |
| Picking the two fighters out of the poses in a still | `StrikeHighlightRules.contenders(_:)` |
| Person boxes for sampling density: Vision `DetectHumanRectanglesRequest` rev 2 every 0.5 s | `FightFrameSheets` (around line 40), `FightSampling.gap`, `farGap` 0.7, `minFarRun` 3 s |
| Placement of technique figures: model pointing on a ruled still, then a ruled close-up per fighter | `TechniqueFrames.ruled`, `TechniqueFrames.figures`, `TechniqueAnalysis.place(_:spots:aspect:)`; `place(_:poses:aspect:)` kept but unused |
| An existing framing tracker: largest two boxes, VIP matched by a colour histogram | `Services/Framing/FighterTrackingAdapter.swift`, `AppearanceSignature` (`CenterStageService.swift`) |
| Other Vision person-box readers, out of scope here | `SampledFrameCache`, `CenterStageService`, `Script/MCP/FrameSampler` |
| Fighters: person keys with a name and a kit descriptor; no corner or colour | `VideoPersonRecord`, `Database.fetchVideoPeople(videoID:)` |
| Precedent for a converted model: PyTorch to Core ML by a script, bundled as `.mlpackage` | `scripts/convert_speaker_embedding.py`, `Resources/SpeakerEmbedding.mlpackage`, `Services/SpeakerEmbedder.swift` |
| Throttling for Vision and media work | `MediaWorkScheduler.current.acquire(.vision)` |

## Choice of model

Chosen after the trial: **YOLOX-m person detector (trained on Human-Art) + RTMPose-m (body7)**, the pair OpenMMLab's rtmlib ships as its "balanced" mode (Apache-2.0 code). The draft named RTMDet, but rtmlib's ready ONNX exports use YOLOX, which is also Apache-2.0. Both models convert to Core ML with `scripts/convert_fighter_pose.py`.

Also tried in phase 0, because they cost almost nothing to add:

- **Vision `DetectHumanBodyPose3DRequest`**: built in, no bundle cost. Unlikely to fix occlusion, but cheap to measure.
- **Vision as today**, as the baseline.

Ruled out:

- **Ultralytics YOLO-pose**: AGPL-3.0. Shipping it in a signed app means AGPL obligations or a paid licence. Not without a decision from the user.
- **Cloud pose APIs**: per-frame upload cost and latency for something that runs at 15 to 30 frames a second.

Joint mapping: RTMPose returns the 17 COCO keypoints. Map them to `StrikeHighlightRules.Joint`: nose, shoulders, elbows, wrists, hips, knees and ankles directly; `neck` = midpoint of the shoulders, `root` = midpoint of the hips. Eyes and ears are dropped for now. No consumer has to change its joint vocabulary.

## Trial results (phase 0, 2026-12-04)

Tools: rtmlib ONNX models, converted to Core ML, compared with Vision through a small Swift tool calling the same `DetectHumanBodyPoseRequest` with the app's 0.25 confidence filter. The tools and outputs are in the session scratchpad and are not durable; the conversion is reproducible with `scripts/convert_fighter_pose.py`. The trial did not use the planned XCTest harness, because the Python and Swift tools were quicker to iterate with.

"Both fighters" = two poses with at least 8 confident joints and a mostly bare torso. This is an automatic count, checked by eye on all 54 Blachowicz strike frames. The bare-torso check sometimes also counts the referee (61.61, 28.04), so the by-eye count is the one that matters.

| Footage | Frames | Vision 2D | Vision 3D | RTM (shipped config) |
| --- | --- | --- | --- | --- |
| Blachowicz vs Ulberg, scored strike frames | 54 | 26 (48%) | 0 (it returns one person) | 49 (91%); by eye about 48 |
| Blachowicz vs Ulberg, every 0.5 s | 172 | 115 (67%) | not run | 159 (92%) |
| Du Plessis vs Strickland, scored strike frames | 18 | 7 (39%) | not run | 17 (94%) |

- **Known failures in the trial:** Vision took the referee for a fighter at 61.61 and misread the kicking leg at 82.65; RTM got both right. RTM's misses are clinches where two bodies overlap (0.00, 5.75, 58.11) and broadcast close-ups (77.40), plus loose skeletons on two close-up frames (67.63, 67.88).
- **Pad-work training video** (tight vertical close-ups, coach in a shirt): RTM found the athlete in nearly every frame, while Vision usually found nothing. On tight crops RTM invents hips and legs that are out of frame with moderate confidence, so `FighterTracks` must drop joints at or past the frame edge.
- **No sparring video** was available on this Mac (the sparring clips are on Drive only). A sparring check is owed before phase 3 ships.
- **Joint accuracy** was judged by eye, not measured against hand-placed joints. Wrists and ankles sit on gloves and feet in the large majority of strike frames.

Model variants (Blachowicz strike frames; joint shift compared with the ONNX reference, in frame heights):

| Variant | Size | Both fighters | Joints shifted > 5% |
| --- | --- | --- | --- |
| Detector float16 + pose float32 | 49 + 52 MB | 50 (93%) | 0.4% |
| Detector float16 + pose float16 | 49 + 26 MB | 49 | 3.9% |
| Detector 8-bit + pose 8-bit | 24 + 13 MB | 47 | 6.5% |
| **Detector 8-bit + pose mixed (float16, matmul/norm in float32)** | **24 + 27 MB** | **49 (91%)** | **about 1%** |
| YOLOX-tiny detector + pose float32 | 10 + 52 MB | 43 (80%): loses fighters in clinches | |
| RTMPose-x (large) | about 300 MB | 47 (87%) | |

Speed on this Mac (M4 Pro), Core ML called from Swift, compute units all: detector 25.4 ms a frame, pose 4.1 ms a person. With about 3 people a frame (two fighters and the referee) that is about 38 ms a frame. Image decoding and cropping are not included.

**Gate:** both fighters in 91% of strike frames against 48% for Vision (target 85%); about 38 ms a frame (target 40); 51 MB (budget 30 to 60). Passed. The speed margin is small: phase 2 should pose only the largest three boxes and may run the detector every other frame, carrying boxes between detections.

## Design

### `FighterPose` (`Services/FighterTracking/FighterPose.swift`)

`nonisolated enum`. `static func poses(_ image: CGImage) async -> [StrikeHighlightRules.Pose]?`: detector, crop per person, pose model, map joints, bare-torso share as today. It takes the `.vision` permit from `MediaWorkScheduler`. A `Backend` switch (`vision`, `rtm`; the default is `rtm` once phase 0 passes, and `vision` is used when the model fails to load) chooses the engine, so every consumer can be compared and rolled back.

### `FighterTracks` (`Services/FighterTracking/FighterTracks.swift`, pure, tested)

Input: poses per frame time. Output: `[Track]`, each with a stable id, per-frame box and joints, and a `role` (`fighter`, `referee`, `other`).

- Association frame to frame: box IoU first, then joint distance, then `AppearanceSignature` distance (reuse the existing histogram) to recover after a clinch or crossover.
- Short gaps (up to 0.5 s) are bridged by carrying the last pose forward and marking it `estimated`, so a single missed frame does not end a track.
- Referee and crowd rejection: the two fighters are the two longest tracks with a high bare-torso share or a kit match. The referee is the shirted track that is in frame often but never in contact. Crowd tracks are small and do not move with the action.
- Binding to people: each fighter track is matched to a `VideoPersonRecord` by kit descriptor colour against the track's torso and shorts colour. A track that cannot be bound stays `fighter` with no key, and consumers fall back to today's behaviour.

### `FighterTrackCache` (`Services/FighterTracking/FighterTrackCache.swift`)

Tracks for a time range of a video, kept on disk under the data folder as a re-derivable cache (like the frame caches), keyed by video id, file size and modification date (`FileManager.attributesOfItem`, never `URL.resourceValues`). Not synced through Team Sync: any Mac can recompute it.

Sampling: 15 frames a second inside requested ranges (a punch lasts about 0.2 s, so this gives 3 frames per punch), decoded with the existing frame readers, off the main actor.

### Fighter fixes, synced (`fighter_bindings`)

Tracks are a per-Mac cache and their ids mean nothing on another Mac, so a fix cannot name a track. It names a place in the picture instead: "at time t, the person whose box contains point p is person key K". Times, 0…1 coordinates and person keys are portable, as they are for technique analyses.

- Table `fighter_bindings`: video, random `binding_key`, `time`, `x`, `y`, `person_key`, created time. A Team Sync footage table (`SyncTable` "fighter_bindings", natural key video + `binding_key`), referencing the video by its sync id as everywhere else.
- Applying fixes: after tracking, `FighterTracks.apply(_ bindings:)` (pure) finds the track whose box contains the point at that time and binds it to the key. If the other fighter was bound to that key, it gets the remaining fighter's key. A fix holds for the whole track, which runs until the tracker loses identity. A fix whose point falls on no track is ignored and kept.
- "Swap fighters" writes two rows, one for each fighter at the shown frame. "Reset fixes" (confirmed) deletes the video's rows for the team.
- A pull that brings new rows bumps a revision, so open views re-apply bindings from the cached tracks without recomputing them.
- Versions: the next local schema and the next Team Sync schema numbers at implementation time, with a server migration under `supabase/migrations/`. Apply it only with the release that ships the client, because the sync schema gate needs an exact match.

### Consumers, in order of change

1. **Technique drawings.** `TechniqueAnalysis.place` gets a third path: snap the model's pointed spot to the nearest joint of the bound fighter when one is within a small radius (the refinement the technique plan already names). When the moment's fighters are both tracked and bound, skip the second pointing call (the per-fighter close-up).
2. **Fight scoring sampling.** `FightSampling.gap` reads the gap from tracks. A gap that holds across tracked frames is trusted sooner than `minFarRun`, so fewer stretches are sampled densely and calls get cheaper.
3. **Strike highlights.** `StrikeHighlightFinder` reads the bound fighter's joints from tracks instead of calling `poses` and `contenders` on one still.
4. **Strike candidates (phase 4).** Pure `StrikeCandidates`: wrist and ankle speed per tracked fighter, relative to body height, gives candidate strike times. These are passed to the scoring prompt as hints and used to pick which stills go on the sheets. The AI still decides what landed.

Framing (`FighterTrackingAdapter`, `CenterStageService`) is out of scope. It could move onto tracks later as a separate change.

### Where it runs

No new modal and no new long synchronous work. The tracking pass runs inside the jobs that already exist (fight scoring, strike highlights, technique analysis) as a first step with its own progress line ("Tracking fighters, part n of m"), and stops with the job's Stop button. If the cache is warm, the step is skipped.

### Visible control

Settings › AI (fight section): "Body detector: Built-in (Apple Vision) / Fighter model". The field is Optional in `AppSettings` (nil means the default chosen after phase 0). The fight action detail shows "Tracked" or "Not tracked" next to the fighter names, so a wrong binding can be seen. Fixing it ("Swap fighters", which syncs, see above) is a button there, not a context-menu item.

## Phases

0. **Trial (Claude, no app code).**
   - `scripts/convert_fighter_pose.py` (pattern of `convert_speaker_embedding.py`): RTMDet-m and RTMPose-m to `.mlpackage`, outputs checked against the PyTorch run on a few stills.
   - Harness test `ClipBuilderTests/Integration/FighterPoseDiagnosticTests.swift` (env `CLIPBUILDER_FIGHTERPOSE_*`, like `TechniqueDiagnosticTests`) on "Blachowicz vs Ulberg - R3 Final Minute.MP4" and one sparring video with a different camera.
   - Measured per backend (Vision 2D, Vision 3D, RTM): share of frames with both fighters found; referee taken for a fighter; joint error on 40 hand-checked strike frames (wrists, ankles, head); milliseconds per frame on this Mac; package size.
   - Results table goes into this file. **Gate:** go on only if RTM finds both fighters in at least 85% of strike frames, against Vision's roughly 65%, at no more than 40 ms a frame. Otherwise stop and record why.
1. **`FighterPose` + bundled model.** Run `scripts/convert_fighter_pose.py ClipBuilder/Resources` to get `FighterDetector.mlpackage` and `FighterPose.mlpackage`. Pre- and post-processing are in the script's header: letterbox and pad 114 for the detector, NMS in Swift (score > 0.3, IoU 0.65), affine crop with mean and std for the pose model, SimCC argmax / 2 for keypoints. A pure test checks the Swift SimCC decode and NMS against numbers taken from the Python run. Backend switch, joint mapping, setting. Tests: joint mapping, neck and root midpoints, Vision fallback when the model fails to load.
2. **`FighterTracks` + cache + synced fixes.** Association, gap bridging, role rejection, binding to people, the `fighter_bindings` table with its Team Sync entry and server migration, Swap fighters and Reset fixes. Tests on synthetic pose sequences: crossover, clinch, referee walking between, one missed frame, a fighter who leaves the frame.
3. **Consumers 1 to 3.** Technique snapping and skipping the second pointing call, sampling gap, strike highlights. Re-run the technique trial: figures placed, and AI calls per moment before and after.
4. **Strike candidates.** `StrikeCandidates` with tests on recorded tracks. Measured against corrected `fight_events` on videos the user has already corrected: share of real strikes that got a candidate (recall), and candidates per real strike.
5. **Strike classifier, gated (2026-12-05).** A classifier from pose sequences around labelled fight events, to name the technique of a strike candidate and drop non-strikes before the scoring call.
   - `Services/FighterTracking/StrikeSequences.swift` (pure): a label per scored strike (`StrikeDetail` technique), "none" labels at least 1 s from any event, 10-still windows (0.6 s before, 0.3 s after) of the attacker's 13 joints relative to the hips in body heights, mirrored so the opponent is to the right, plus the opponent's hips and nose; Create ML activity CSV export.
   - Harness `ClipBuilderTests/Integration/StrikeSequenceDiagnosticTests.swift` (env `CLIPBUILDER_STRIKESEQ_DIR`): tracks each listed video, builds the examples, holds out every fifth, trains `MLBoostedTreeClassifier` on the flattened windows, reports held-out accuracy against always guessing the commonest label.
   - **Gate:** a classifier goes into the app only when it is trained on hand-corrected labels (events the user corrected or confirmed, not the scorer's own output), at least 100 examples per technique across at least five videos, and its held-out accuracy, measured with whole videos held out, beats the majority guess by 20 points. Until then the scorer's text rules (`FightScoringLearning`) stay.

Who implements: Claude runs phase 0. If it passes and the user accepts this plan, Codex implements phases 1 to 4 from this spec, and Claude builds, tests and drives each one live.

## Implementation notes (2026-12-05)

Files: `Services/FighterTracking/FighterPose.swift` (models, pre and post processing, backend switch), `FighterTracks.swift` (pure tracking, roles, binding), `FighterTracking.swift` (stills at 10 a second, per-video pose cache), `StrikeCandidates.swift`; `Resources/FighterBodyDetector.mlpackage`, `FighterBodyPose.mlpackage`, `FighterBody-NOTICE.txt` (renamed from the names in phase 1: an mlpackage generates a class with its own name, which clashed with the `FighterPose` enum); `Data/Database+FighterBindings.swift`; `App/AppStore+FighterTracking.swift`; `Views/Fight/FighterTrackingRow.swift`; `Views/Settings/FighterBodyDetectorSection.swift`; `supabase/migrations/20261204120000_fighter_bindings.sql` (NOT applied; sets server schema 18, so apply only with the release that ships this client).

- Setting: Settings, AI, On-Device, "Fight footage", Body detector (`AIConfig.bodyDetector`, nil = fighter model). Vision is used when the model fails to load.
- Schema: `Database.schemaVersion` 57 (`fighter_bindings`), `SyncEngine.understoodSchemaVersion` 18, `SyncTable` entry with natural key (video_id, binding_key). `TeamSyncState` bumps `fighterBindingRevision` on a pull.
- Control: a row under the preview in the fight action detail (`FightActionDetailSheet`): who is on the left and right at the selected action, "Who Is Who" menu, "Swap Fighters", "Reset Fixes" (confirmed; removes them for the team).
- Technique: `AppStore.trackedFighters` tracks 0.6 s before to 0.2 s after each moment; when both fighters are seen, their boxes replace the box call (`TechniqueFrames.figures(tracked:)`) and pointed spots snap to the nearer joint of the part within 0.05 of frame height or 1.5 spot radii (`TechniqueAnalysis.snapped`). The technique trial was not re-run, so AI calls before and after were not measured on a real run.
- Sampling: `FightFrameSheets.probes` measures the gap from the fighter model's people; far stretches need 2 s (`trackedFarRun`) instead of `minFarRun`.
- Strike candidates: measured on the Blachowicz vs Ulberg final minute (86 s, 862 stills, both fighters in 820) against the 53 strikes in its scored events (AI-scored, not corrected by hand): at speed 2.0 body heights a second, end within 0.35 body heights of the opponent's head or trunk, closing 0.03, 50 candidates, 81% of strikes within 0.5 s of one, 84% of candidates on a strike against 42% by chance. Tracking took 52 s in Debug. Hints go into the scoring prompt as "MOTION TRACKING" lines when the fighter model is on; whether they raise the scorer's recall was not measured.
- Pose cache: about 2.3 MB per 86 s of footage (about 100 MB an hour) under the cache folder; not pruned.
- Tracks fragment: 139 tracks on that 86 s, fighter tracks of 5 to 35 s. Binding is per track, so a fix holds only until the tracker loses that person.

- Live check (2026-12-05, scratch Debug instance on a copy of the profile, sync unbound): Fight tab of File Details, action at 4.75 s: "Blachowicz on the left, Ulberg on the right", which matches the frame. Swap Fighters wrote two `fighter_bindings` rows (Ulberg at x 0.385, Blachowicz at 0.548) and the row flipped; Reset Fixes asked, then removed both. The status label was cut to "Ulber…" beside three buttons, so it now has its own line above them.
- Technique re-trial (Sonnet 5.5, 3 moments of the Blachowicz video, whole / box call + zoom / tracked): tracked found both fighters at all three, made one AI call per moment instead of two and took 6 to 8 s against 9 to 10 s; arrows from the glove to the head as good as the zoom mode. Where the lead foot is out of frame both zoom and tracked put the cross on the score bug.

## Review fixes (2026-12-05)

A read-only review by Gemini 4 Neon (Antigravity) found 16 defects and, on a
second pass, 4 in the fixes. All are fixed:

- The models run off the caller's actor (`@concurrent` on `FighterPose.people`,
  `FighterTracking.tracks`/`frames`, `StrikeCandidates.hints`); `FighterPose.active`
  and Settings use `loadable`, which never loads and never waits on a load.
- Cache saves are serialised across instances; a cancelled read returns nil.
- Fixes apply oldest first (`ORDER BY created_at, id`), the newest wins; a fix
  binds the fighter whose box centre is nearest its point (clinch swaps).
- Reading windows stretch to every fix within 6 s (`FighterTracking.window(...fixes:)`).
- The roster is the bout's two (`FighterTracks.bout`): scored fighters, else
  two people, else the two described in shorts or trunks, else none.
- Roles compare height with tracks seen at the same time; with nobody
  bare-chested the longest comparable tracks are fighters, at most two at
  any still (untested on real sparring footage).
- Track steps scale x by the frame's aspect; `maximumStep` retuned 0.5 → 0.8
  (86 s bout: candidates find 82% of strikes, 80% of candidates on one).
- "short" no longer counts as a garment; probes drop small bodies before
  picking contenders; training examples follow the attacker's track; fixes
  follow person merges, reassignments and deletions; the tracking row's
  buttons wait for the moment's own reading; model outputs are read by stride.

## Phase 5 results (2026-12-05)

Labels available: 74 scored events in the three fight videos on this Mac, only the Blachowicz one with techniques recorded (older scoring stored none), and 2 hand corrections in the whole library, both removals. Examples: 37 from Blachowicz (17 punch, 8 kick, 12 none), 33 none from Du Plessis, none from Prates (one fighter in the roster). Boosted trees: training accuracy 1.00, held-out 0.71 on 14 examples against 0.64 for always guessing the commonest label. That is noise on scorer labels; the gate is not met and nothing ships. The next step is collecting corrected events, not training.

## Tests

- `FighterPoseTests`: COCO-to-Joint mapping, midpoints, confidence filter, backend fallback.
- `FighterTracksTests`: the synthetic sequences above; role assignment; binding by kit colour; a track that is not bound.
- `FighterBindingTests`: a fix binds the track at its point, the other fighter takes the remaining key, a fix on no track is ignored; `DatabaseFighterBindingTests` round-trip; `SyncFighterBindingTests` (pattern of `SyncTechniqueTests`).
- `FighterTrackCacheTests`: key changes when the file changes; ranges merge; a stale cache is ignored.
- `TechniqueAnalysisTests`: snapping a spot to a joint, and no snap beyond the radius.
- `FightSamplingTests`: gap from tracks; sparse stretches confirmed sooner.
- `StrikeCandidatesTests`: speed peaks, body-height scaling, a feint that should not count.
- `StrikeSequencesTests`: negatives clear of events, window size, mirroring, attacker by key or frame side, CSV layout.

## Risks

- **Conversion.** RTMDet's post-processing (NMS) may not convert cleanly. Fallback: convert only the network and do NMS in Swift.
- **Bundle size.** Medium models together are likely 30 to 60 MB, which the user accepted. If the medium sizes go over that, phase 0 measures the small sizes as well.
- **Speed.** 15 frames a second over a 20-minute fight is 18,000 frames. The tracking pass only runs over ranges a job asks for (scored events and segments), never the whole file by default.
- **Binding by kit colour** fails when both fighters wear similar shorts or the light changes colours. Such tracks stay unbound, and the user can swap fighters.
- **Licence of the weights.** The code is Apache-2.0, and COCO annotations are CC BY 4.0. Check each checkpoint's model card before bundling it.
