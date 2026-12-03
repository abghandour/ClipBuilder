# Technique Analysis Plan: AI breakdown of sparring and fight footage

Date: 2026-12-01. Status: accepted by the user 2026-12-01. Built and compiling, uncommitted: phase 1 (model and rules), phase 2 (prompt trial, see Trial results), phase 3 (job), phase 4 (review sheet, entry buttons), phase 5 (Commentary card in the drawing editor) and phase 6 (overlay text in renders and the Builder preview, derived from the hold clips by `TelestrationCaptions`; the Express side players do not show it). Phase 7 (generated voice) built too, except drawings on dubbed reels and hiding the sentence captions. Phase 8 (saved analyses shared through Team Sync, see "Saved and shared") built too; its server migration is written and not applied. Nothing seen live yet. Decided 2026-12-01 after the trial: placement by model pointing; commentary length is the user's choice (Short, Medium, Long; default Short). Mockups: https://claude.ai/artifact/XFhgvf6hN75e3DStPuFPv2

## What the user asked for

An "Analyze Technique" AI task for sparring and fight videos. The user picks a segment or lets it run over the whole video. The result is feedback for viewers of a reel, shown with the drawing tools (the telestrator): the picture pauses, figures are drawn on, a short text shows. Each moment also carries a spoken-critique script that is synced to the figures, so a voice can be generated for it later. The user can always edit the text, the script and the drawing, because the AI will sometimes be wrong.

## Decisions (user, 2026-12-01)

1. Feedback in the rendered clip is a text overlay during the pause.
2. The commentary is written for viewers, not as coaching notes for the fighter.
3. Controls go on the fight action views and the Express Footage list, with the Reel panel kept in step.
4. Each moment has a verbal critique script synced with the animation; the voice itself is generated later.
5. Nothing the AI produced is final: text, script, figure order, figure shapes and timing are editable before and after a moment is added.

## Ground truth (read 2026-12-01)

| Thing | Where |
| --- | --- |
| A drawing: figures in 0...1 of the SOURCE frame, top-left origin; every figure takes one `drawSpeed` slot in order; no text or note field anywhere | `Services/Telestration.swift` |
| Decoding is `decodeIfPresent` per key with explicit `CodingKeys`; an unknown key is dropped on re-encode, so new fields must be added to the keys | `Telestration.init(from:)`, `Figure.init(from:)` |
| The only place figure timing is computed | `Telestration.duration`, `TelestrationRules.state(of:at:)` |
| Drawings are stored per video and moment, local, not synced | `telestrations` table, `Data/Database+Telestrations.swift` |
| Express/Wizard: every drawing whose time falls inside a clip's source range is applied, no per-clip attach step; skipped on dubbed reels; the whole drawing must last 0.05...40 s; at most 8 per clip | `WizardSharedPauses.candidates`, `WizardStrikePauses.timing`, `StrikeFreezeRules.drawingHoldRange` |
| Builder: the drawing lives on a hold clip in the timeline document, not in the table | `TimelineClip.telestration`, `BuilderStore.drawOnPause` |
| The painter strokes paths and one SF Symbol; it draws no text | `Services/TelestrationPainter.swift` |
| Text layers are shifted across a pause; a layer that starts at the pause shows on the held frame | `WizardStrikePauses.mapLayers`, `Timing.outputTime` |
| Fight scoring samples 4 stills a second, 4 to a stamped sheet, at most 12 s per call, 3 calls at once | `FightSampling`, `FightFrameSheets.frames(url:sheets:cached:)` |
| Scored events per video: time, fighter key, action, `StrikeDetail` | `fight_events`, `Database.fetchFightEvents(videoID:)`, `AppStore.fightEvents` |
| Fighters are person keys with a name and a kit descriptor; there is no corner or colour | `VideoPersonRecord`, `Database.fetchVideoPeople(videoID:)` |
| Body joints from one still, 15 joints, 0...1 top-left; nothing binds a skeleton to a person key | `StrikeHighlightFinder.poses(_:)`, `StrikeHighlightRules.Pose`, `contenders(_:)` |
| A voice take is tied to a clip's source position, recorded from the microphone only; the low-level entry is `Database.saveVoiceTake` | `VoiceOverLibrary.finishRecording`, `Data/Database+VoiceTakes.swift` |
| Text to speech, any engine, text in and an audio file out | `DubSynthesizer.synthesize(text:voice:rate:)` |
| Background jobs with status row, Stop and a review sheet from the root view | `AppJobs.start`, `AppJobResult`, `Views/AppJobReviewSheet.swift` |
| New AI task: enum case, `configurable`, three `AICatalog` tables; checked by `AITaskRegistryTests`, `AICatalogModelsTests` | `Services/AITask.swift`, `Data/AppSettings.swift` |

## Design

### What a moment is

The model returns moments. Each has a time, the fighter it is about, which side of the frame that fighter is on, a title for the review list, the overlay text (a kicker of at most three words and one line), up to four figures, a spoken sentence per figure, and a closing spoken sentence.

The model never gives coordinates. A figure names body parts ("lead hand", "chin", "rear foot") of "the fighter" or "the opponent". The app reads the body joints from the frame at that moment and places the figure on them:

- oval, rectangle, X: a box round one body part, sized from the fighter's height.
- arrow, line: from one body part to another, possibly across fighters.
- The model's left/right side of the frame picks which skeleton is the fighter; the other is the opponent. "Lead" and "rear" are resolved by which hand or foot is nearer the opponent.
- A figure whose joints were not found is dropped. A moment that loses all its figures stays in the review as "text only" and the user draws it by hand or discards it.

### Storage: on the drawing itself

Everything rides on `Telestration`, so it is saved, copied, rendered and edited wherever the drawing is. All new properties are Optional and added to the `CodingKeys`.

- `Telestration.caption: Caption?` with `kicker` and `line`: the overlay text.
- `Telestration.summary: String?`: the spoken sentence after the last figure.
- `Figure.say: String?`: the spoken sentence that goes with this figure. It stays with the figure through reorder and delete.
- `Figure.wait: Double?`: seconds the drawing waits before this figure starts. This is the sync: the figure starts when its sentence starts.

`duration` becomes the sum of the waits + figures x `drawSpeed` + `stay` + `fade`, and `state(of:at:)` starts each figure after the waits before it. A drawing with no waits behaves exactly as today.

### The spoken script and its sync (`Services/TelestrationScript.swift`, pure)

- `cues(of:)`: the script as a list of (start second inside the pause, text), in figure order, then the summary. This is what a voice generator, a subtitle track or a teleprompter reads.
- `paced(_:durations:)`: sets each figure's `wait` and the drawing's `stay` so that a figure begins as its sentence begins and the next one waits until that sentence is over. Without measured audio it estimates from the word count (2.6 words a second); with measured clip lengths it uses those. The same function serves the first draft and the later generated voice.
- `transcript(of:)`: the script as plain text for copying.
- The whole drawing is kept within the 40 s render limit: the prompt caps a moment at four figures and 22 words a sentence, and `paced` trims waits when the total would pass the limit.

### The AI task (`Services/TechniqueAnalysis.swift`, pure)

- `AITask.technique`, label "Technique analysis", routed in Settings. Images are required, so the chain holds only providers that take images.
- `prompt(window:fighters:events:)`: the fighters by name and kit, the scored events in the window as hints, the audience (viewers of a short reel: plain words, no jargon without a gloss, describe what is visible, never guess intent), the allowed body parts, figure kinds and colours, and the JSON shape.
- `parse(_:window:fighters:)`: lenient. Times are clamped to the window and snapped to a sampled still, unknown kinds and parts are dropped, text is trimmed to the limits, at most one moment per 4 s and six per window.
- `place(_:poses:aspect:)`: the body-part rules above; returns the figures that could be placed.
- `windows(scope:events:duration:)`: a chosen segment is cut into windows of at most 12 s. Whole video analyses only the scored events' ranges (merged, padded), so a 20-minute file costs a call per exchange, not a hundred.

### The job

`AppStore.startTechniqueAnalysis(video:scope:fighterKey:)` starts an `AppJobs` job (`.techniqueAnalysis`). Per window: frame sheets through `FightFrameSheets`, one `ai.call(task: .technique, frames:)`, parse, then one still and one pose read per moment, place. Windows run three at a time. Progress is "part n of m". The result is `AppJobResult.techniqueAnalysis(TechniqueReview)`; no moment is saved by the job.

### Review (`Views/Technique/TechniqueReviewSheet.swift`)

Opened from the status bar through `AppJobReviewSheet`. Left: the moments with a keep checkbox, time, fighter, title and line. Right, for the selected moment: the frozen frame with the figures and the overlay text, editable kicker and line, the script (one editable sentence per figure, plus the summary), Play (the animation at the script's pace), Edit Drawing (the telestrator sheet on this drawing), Discard. "Add n to Video" saves the kept moments as `TelestrationRecord`s. A moment within 0.25 s of an existing drawing is flagged and replaces it only if the user says so.

### Editing later

The telestrator sheet gets a Commentary card in its inspector: kicker, line, summary, and for the selected figure its sentence and its wait. "Pace to the script" reruns `paced`. So a drawing made by the AI and one made by hand are edited in the same place, and a hand-made drawing can be given a script too.

### Overlay text in the picture

The caption is drawn in output space, after the crop, for exactly the length of the pause, through the existing text overlay renderer (a kicker over one line, boxed). The drawing itself stays on the source pixels. Express attaches it where the hold piece is made (`StrikeFreezeRules.pieces` / `WizardStrikePauses.preparePauses`); the Builder adds a `TextOverlayItem` spanning the hold when a drawing with a caption is placed. The previews draw the same text.

### Voice (phase 7, designed and mostly built 2026-12-01)

Read for this: `Services/Dubbing/DubSynthesizer.swift`, `App/VoiceOverLibrary.swift`, `Data/Database+VoiceTakes.swift`, `Services/Voice/VoiceOverPlacement.swift`, `Views/Telestrator/TelestratorVoiceControls.swift`.

What exists and is reused as is:

- `DubSynthesizer.synthesize(text:voice:rate:)` returns an audio file for one sentence, cached by voice, rate and text. It serves Mac voices, the Siri shortcuts and ElevenLabs, so the voice picker and its rules (`VoicePickerRules`) carry over.
- A voice take (`VoiceTake`) already lands inside a pause: `sourceTime` is the paused frame and `holdOffset` the second inside the pause at which it starts (`VoiceOverPlacement.place`). The mixer puts takes over the reel's sound at the profile's bed level (`VoiceOverPreferences.bedLevel`, default 0.25), and a take carries its caption text, word clocks and translations.
- The drawing editor already has a voice card (`TelestratorVoiceControls`) that records a take over the paused drawing and lists the takes of this clip. It appears where the editor was opened with a `TelestratorVoice` (the reel's project and videos).

What is new:

1. `TelestrationVoice` (Services, pure, tested): from a drawing and the measured length of each sentence, the paced drawing (`TelestrationScript.paced(_:durations:)`) and one planned take per cue (`holdOffset` = the cue's start, `text` = the sentence). Also `isStale(take, drawing)`: a generated take whose text is no longer a sentence of the drawing.
2. `VoiceOverLibrary.addGenerated(...)`: saves a take from a file that did not come from the microphone, through the same queue as recordings, with its caption already written (`state = .done`, word clocks spread evenly over the audio) so no transcription pass runs. The synthesizer's `.caf` is converted to the takes' `.m4a` with ffmpeg.
3. A job, `AppJobKind.techniqueVoice` (no review sheet, `needsReview` false): synthesize every sentence 3 at a time, pace the drawing to the measured lengths, save the drawing, replace this drawing's earlier generated takes, add the new ones. Progress "sentence n of m". A failed sentence leaves the drawing paced to the estimate for that sentence and says so in the status line.
4. Marking a take as generated and tying it to its drawing: the take id is `tts-<telestration id>-<n>` and nothing is added to the table. (A new column would also need a Supabase migration if voice takes are in Team Sync; the id avoids that.)
5. Controls: "Generate Voice" in the drawing editor's Commentary card, with the voice picker, shown where the editor has a `TelestratorVoice`; the same button per moment in the Technique review sheet is not possible before "Add to Video" (a take needs the saved drawing and a reel), so the review sheet gets a note instead. Generated takes show in the existing takes list with Delete; a stale one shows "Script changed" and a Regenerate button.

Consequences to accept or change:

- Voice takes belong to a reel's project, drawings to the video. A generated voice is therefore made per reel, from the editor opened on that reel's clip, not once per video. Making it per video would need takes that are not owned by a project.
- Drawings are skipped on dubbed reels (`WizardStrikePauses.preparePauses`: "holds have no speech"). With a generated voice the pause has speech, but it is in the script's language, not the dub's.

Answers (user, 2026-12-01): 1. allow drawings with a generated voice on dubbed reels; 2. one commentary voice per profile; 3. silence under the commentary; 4. no sentence captions; 5. per reel is fine.

Built 2026-12-01 (uncommitted, compiles, `TelestrationVoiceTests` pass, never run in the app, no voice synthesized yet):

- `Services/TelestrationVoice.swift`: sentences in spoken order, `plan` (paced drawing + one take per sentence with `holdOffset` at its cue), stale check, word clocks. A generated take's id is `tts-<project>-<video>-<moment ms>-<n>`; the moment, not the drawing's row id, because the editor works on a drawing that may not be saved yet.
- `VoiceOverLibrary.replaceGenerated`, `AppStore.generateDrawingVoice` (a voice-over job with a status row), `AppStore.setCommentaryVoice` and `ProfileEditingDefaults.commentaryVoice`.
- `VoiceOverMixer.Line.bed`: a generated line takes the reel's own sound to 0 under it; recordings keep the profile's level.
- Generate Voice row and the commentary voice picker in `TelestratorVoiceControls` (Express drawing editor); generated takes are marked in the list, a stale one says "Script changed".

Differences from the design above: the audio is copied as the synthesizer wrote it (`.caf`, or what ElevenLabs returns), not converted to `.m4a`; sentences are synthesized one after another, not three at a time; Regenerate is the same Generate Voice button.

Not built, answer 1 (dubbed reels): dub lines are placed on the cut's unpaused clock and nothing maps them through a pause's timing (`WizardStrikePauses.Timing.outputTime` is applied to text overlays only), so a pause on a dubbed reel would leave every later dub line early by the pause's length. Allowing it needs that mapping in the dub pipeline and a render test (`DubPauseRenderTests`), as a change of its own.

Answer 4 as built: the takes carry their sentence as caption text, so a reel with captions on shows it like any recording's caption. Leaving it out needs a rule in `VoiceOverPlacement.captions`; not done.

Tests: `TelestrationVoiceTests` (planned takes follow the cues; pacing follows measured lengths; stale detection; ids round-trip), a `VoiceOverPlacement` case for three takes inside one hold, and one render comparison by timing and audio (not bytes) of a reel with a voiced pause.

## Trial results (2026-12-01, "Blachowicz vs Ulberg - R3 Final Minute.MP4", 86 s, 8 windows)

Harness: `ClipBuilderTests/Integration/TechniqueDiagnosticTests.swift` (env `CLIPBUILDER_TECHNIQUE_*`).

| Run | Moments | Figures placed | Notes |
| --- | --- | --- | --- |
| Haiku 4.5, first prompt, body joints | 22 | 9 of 24 | Generic advice, 12 moments with no figure, one moment every 4 s. Not usable. |
| Sonnet 5.5, tightened prompt, body joints | 16 | 7 of 32 | Commentary specific and tied to visible events; about 20 s a call. The body detector found one skeleton or none on most strike frames; at 61.61 it took the referee for a fighter, at 82.65 it misread the kicking foot. |
| Sonnet 5.5, tightened prompt, model pointing | 16 | 29 of 32 | A second call per moment on a ruled still (`pointPrompt`, `parseSpots`, `place(_:spots:aspect:)`). Ovals sit on the right body part of the right fighter in most pictures; arrows are rougher (start on the thigh instead of the foot, or too short). By eye about two thirds are usable as they are. |

What changes:

- **Placement is by model pointing**, not body joints. `place(_:poses:aspect:)` stays in the code but is not the path; snapping a pointed spot to a nearby joint is a possible later refinement.
- **The task needs a Sonnet-class model.** The trial's default route answered with Haiku; the catalog chain lists Sonnet first, and the job should warn when the routed model is a small one.
- **A moment must have a figure.** The parser drops moments without one; the prompt forbids general advice and asks for the side to be checked in each still.
- **Pauses were too long.** Two sentences and a summary at up to 22 words each paced to 16 to 18 s. Decided: `TechniqueAnalysis.Depth`, chosen in the start popover and remembered (`techniqueCommentaryDepth`): Short (2 figures, 8 words each, no closing sentence, about 8 s), Medium (3 figures, 12 words, about 15 s), Long (4 figures, 22 words and a closing sentence, about 40 s at most). Every sentence stays editable in the review.

## Saved and shared (phase 8, user request 2026-12-01: "persist the analysis and share it with the team")

- A finished run is stored before its review opens, in `technique_analyses` (`Data/Database+Technique.swift`): video, random `analysis_key`, segment (null for the whole video), depth, focus fighter key, `review_json` (aspect, moments, drawings, counts), provider, model, times. Closing the review or quitting no longer loses it.
- The table is a Team Sync footage table (`SyncTable` "technique_analyses", natural key video + `analysis_key`). Times, fighter keys and 0…1 coordinates are portable; the video travels by its sync id as everywhere else.
- A run over the same footage with the same length and fighter replaces the earlier row in place (same key), so the team sees one row change.
- The Analyze popover lists the video's saved analyses (five newest) with Open: the review sheet opens with no AI call. Edits in the sheet are written back to the row after 0.8 s of quiet and on close. "Delete Analysis" (confirmed) removes it for the team.
- Drawings are shared too (user, 2026-12-01: "share the drawings too"; this replaces the Telestrator plan's "local in the first version"): `telestrations` is a Team Sync footage table with no natural key, so every drawing keeps its own identity and two teammates who each add the same moment both keep theirs. Drawings made before the upgrade are queued on an attached profile. A pull bumps `telestrationRevision` so lists and reel plans reload.
- Voice takes are shared too (user, 2026-12-01: "share the voice takes too"), recorded and generated: `voice_takes` is a Team Sync history table (natural key the take's `id`, references projects and videos). The audio is not on the wire: `Services/Voice/VoiceTakeDrive.swift` uploads it to a "Voice takes" folder in the team's Drive folder (same pattern as `DubTakeDrive`) and records `drive_file_id` on the row; another Mac fetches audio it lacks when the reel's recordings load, after a pull, and before a reel is generated. Without a team Drive folder or a Drive connection the rows still sync and the take is silent on other Macs (the render log says how many were left out).
- Generated take ids are now random (`tts-<uuid>`), not built from local project and video ids, which would have collided between Macs. A moment's generated takes are found by video and time (`TelestrationVoice.belongs`).
- A pending take is captioned only on a Mac that has its audio. A deleted take's audio stays in Drive and on other Macs' disks; nothing sweeps it.
- Not shared: the keep checkboxes.
- Versions: local schema 53 to 56 (the sync triggers are installed by the migration; 54 and 55 were intermediate steps the same day, never released), Team Sync schema 16 to 17. Server migration `supabase/migrations/20261201120000_technique_sharing.sql` (all three tables), to be applied only with the release that ships this client. Until then a build with this change reports the server as not ready and does not sync; once applied, older apps must update to sync. A library opened by this build is refused by 1.171 (newer schema); a backup is written before the upgrade.
- Tests: `DatabaseTechniqueTests` (5), `SyncTechniqueTests` (4), `TelestrationVoiceTests` (6).

## Punished mistakes, shown as clips (user, 2026-12-01, after the first live run)

The user's words: focus on the mistakes that got capitalized on; the clip starts a few seconds before (setup), the critique is given with the animation, then the video continues to show what happened.

- Prompt: a moment is a mistake the opponent punishes within a few seconds, with both halves visible. `fighter` is the one who makes the mistake. `at_time` is the still where the mistake shows and the answer has not landed (never the impact). New `setup_time` and `result_time`. The commentary is said before the viewer has seen the result.
- `Moment.clipStart` / `clipEnd` (optional, so saved analyses still decode) and `Moment.clip(duration:)`: setup 1 to 6 s before the pause (3 s when unnamed), result 0.75 to 6 s after (2.5 s when unnamed).
- Whole-video windows are wider (3 s before a scored event, 2.5 s after) so the model sees the setup and the result. This costs more stills per call.
- Review sheet: each row shows its clip; "Play Clip" plays the source from the setup, pauses under the drawing at the script's pace, then plays the result (`TelestrationPlayback.clip`); Setup and After steppers edit the clip.
- "Add clips to Express" (checkbox, on by default): Add to Video also adds each checked moment's clip to the video's Express fight footage in the open project (`AppStore.addTechniqueClips`), unless an existing clip already shows the moment with its setup and result. The drawing pauses that clip in the reel as any drawing does.
- Tests: two more in `TechniqueAnalysisTests` (14).

## Entry points

Every one is a visible button (icon `figure.boxing` with the label "Analyze Technique"; check Views for an existing fight-analysis icon first):

- `FightActionDetailSheet`: whole video, or the selected action's range.
- Express Footage list toolbar (`RangeReviewView`, beside the Draw button, fight footage only): the selected clip's range.
- Reel panel toolbar (`WizardPreviewList`): the selected row's range. Made in the same pass as the Footage list.

The control opens a small popover: scope (this segment, or whole video with the count of scored exchanges), fighter (both, or one by name), then Analyze. The popover closes at once; the job runs in the background.

## Phases

1. **Model and rules (pure, tested).** The four new fields with their timing, `TelestrationScript`, `TechniqueAnalysis` prompt, parser, placement and windows, `AITask.technique` and its catalog entries. No UI.
2. **Prompt trial on real footage.** A diagnostic test in the style of `SpeakerMapDiagnosticTests` runs the prompt on a window of one of the user's sparring videos and writes the parsed moments and a contact sheet of the placed drawings to scratch. Adjust the prompt before any UI is built. Gate: the user looks at the output.
3. **The job.** Frame sheets, pose reads, `startTechniqueAnalysis`, the job kind and result.
4. **Review sheet and entry points.** Everything in Review and Entry points above; saving to the table.
5. **Commentary in the telestrator sheet.** The inspector card, per-figure wait, "Pace to the script".
6. **Overlay text in previews and renders**, Express then Builder.
7. **Generated voice** from the script: built except dubbed reels (see Voice).

## Tests

- `TelestrationTests`: waits delay figures and lengthen the duration; a drawing without waits is unchanged; the new fields round-trip and old JSON still decodes.
- `TelestrationScriptTests`: cue starts, pacing from word counts and from measured lengths, the 40 s limit.
- `TechniqueAnalysisTests`: the prompt names the fighters and the limits; the parser on a fenced, prose-wrapped sample, on junk, on out-of-window times and unknown parts; placement with two skeletons, one skeleton, a missing joint, lead and rear; windows for a segment and for scored events.
- `AITaskRegistryTests` and `AICatalogModelsTests` cover the new task as they stand.

## Risks

- **Coaching quality.** From stills a model reads positions better than timing. Phase 2 exists to find out before the UI is built.
- **Which skeleton is which fighter.** It rests on the model's left/right answer. When the fighters overlap or the referee is picked up, placement is wrong; the review shows the frame so the user sees it, and Edit Drawing fixes it.
- **The body detector misses a fighter in about a third of fight frames.** Such moments come back as text only.
- **Text-only moments.** A drawing with no figures cannot be saved in the editor today. Phase 4 decides whether a caption-only pause is allowed or the user must add a figure.
- **Dubbed reels skip drawings**, so they also skip this commentary until the voice phase addresses it.

## Arrow placement (user, 2026-12-02)

A live run drew an arrow into the crowd. Cause: with no model chosen for the task, routing gives the provider's default (Haiku 4.5), and a small model cannot read a glove's position off a wide frame. Measured on the trial video at one fixed moment: Haiku on the whole frame put the oval on a sponsor board and the arrow in the crowd; Sonnet 5.5 placed all three figures correctly, at three moments.

- Pointing is now two calls per moment: the fighters' boxes on the ruled still, then the parts on a ruled close-up of each fighter (`TechniqueFrames.figures`). With Haiku the marks then land on the fighters, though still not on the exact part; with Sonnet the result equals the one-call way.
- The Analyze popover names the model that will answer and offers "Use Recommended" when it is a small one.
- Figure anchors may carry the fighter's name in place of "fighter"/"opponent" (Haiku does this; before, such a moment was dropped whole).
- Decided by the user the same day: with no model chosen, Technique analysis runs on the recommended model for its provider (`AICatalog.recommendedWhenUnset`), and the user can still choose another in Settings, AI.
