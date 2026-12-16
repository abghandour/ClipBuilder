# Talking Head video type, per-language Generate, Fill with AI

Date: December 15, 2026. Status: revision 2. Neon's 35 findings (build-debug/review/talking-head/review.md) are folded in. Waiting on the user's OK. Nothing is built.

The user asked for four things:

1. A **Talking Head** video type: short clips with one speaker in focus. The app only transcribes them and allows light transcript edits.
2. A **Talking Head recipe** with captions and a title overlay, matching the reference reel (`IMG_5774.mov`, 13.7 s, 1080×1920).
3. **Multi-language Generate.** When dub is on, Generate can make the native language, any dubbed language, or all of them, for any number of languages.
   - The button is split like Sources' Analyze: the main part generates all languages and the menu picks one.
   - Generate warns when a language's transcript has not been reviewed.
4. **Fill with AI** in the Overlays section of the Full wizard and Express. The user picks the fields the model fills and adds an optional prompt, then reviews the proposal before it is applied.

The user's answers on December 15, 2026:

- **Where to make one:** in Express or Neo through the recipe, plus a one-click button on Sources.
- **"Reviewed" means:** an explicit Mark Reviewed for each language. Any later AI rewrite clears it, and it syncs to teammates.
- **Fill with AI result:** reviewed before it is applied. Each field shows its current and proposed value with a checkbox, Apply writes one undo step, and Try Again asks again.
- **Title text:** the AI writes it from the transcript and the user can edit it.

## The reference look

- **Title:** about five words, all caps, condensed sans, white with a soft shadow. It is centered at about 67% of the frame height and shows from 0 to about 3.5 s. Example: "O'MALLEY'S $200 MILLION ENVY!".
- **Captions build up word by word.** A page grows to two lines and is then replaced.
  - The word being spoken is red (about `#e0201b`). Every word has a white glow.
  - Short function words ("and", "is", "of", "so") are drawn at about 60% size.
  - Each page changes alignment (leading, center or trailing) and height (about 50–64% of the frame), and stays above the title while the title is on screen.
- There is no B-roll, music or transitions. The whole clip is used.

---

## Phase 0: the `talkingHead` video type

### Model (`Data/Models.swift:112`)

`case talkingHead = "talking_head"`, labeled "Talking Head". `usesPodcastPass` stays false. Add `transcriptOnly: Bool { self == .talkingHead }`.

### Switches and type sets

| Place | `.talkingHead` |
| --- | --- |
| `Models.swift:121` `label` | "Talking Head" |
| `Framing.swift:209` `FramingMenu.allowed` | `[.centerStage, .original]`. Not `.speakerFocus`, which `FramingPlanner.swift:23` rejects without speaker turns |
| `SceneSearchExamples.swift:17` | interview examples |
| `VoiceCloneSampler.swift:246` `noiseSuggestion` | its own wording, "talking-head audio" |
| `AnalysisSteps.swift:51` `expected` | `[.transcript]` |
| `SmartSampling.swift:50` | skip the dense pass |
| `VIPRules.swift:8` `fallback` | marks the sole or primary speaker as VIP. The `.interview` rule needs at least 2 speakers and returns `[]` here |
| `VIPRules.swift:30` `promptGuidance` | "mark the person speaking to camera as VIP" |
| `SpeechPolish.swift:102` `wizardDefault` | on, as for interview |
| `AppStore+Neo.swift:286` `conversational` | true, so `formatPreset` stays "podcast" and no pacing or beat snap runs |

`FightStorySheet.swift:231` and `StrikeStatsScope.swift:14` are type sets, not switches. They stay as they are.

### Analysis

- **`AnalysisCoverage`**
  - `report` (`:86`): for a `transcriptOnly` type, a usable transcript is up to date whether or not a run exists. This covers a video re-typed after an earlier run, which today reports `.outdated` while `missing` returns `[]`. A transcript that exists but is unusable is `.needsAnalysis`.
  - `Action` gets `.transcribe`. `action(for:type:)` and `message(for:type:)` say "Transcribe".
- **Sources Analyze.** `runMissingAnalysisSteps` (`AppStore+Analysis.swift:990`, `:1081`) already sends `[.transcript]` to `transcribe(video:)`. `analyze(videos:)` (`:315`) routes `transcriptOnly` videos to that same helper at the top, so both paths behave the same. The helper creates no checkpoint, scenes, people pass, fight scoring, or "Scenes and people are ready" message. The transcript is always on, whatever the UserDefaults toggle says.
- **Speaker.**
  - A new Optional `BrandProfile.defaultSpeakerKey: String?`, added to `TeamProfileDocument.keys` and edited in Settings › People. When it is unset, the profile's only non-hidden person is used if there is exactly one; otherwise the video stays unassigned until someone is picked in the transcript sheet or Neo.
  - Assigning the person writes `video_people` (`vip = 1`) and one whole-video `speaker_turns` row. Captions, name tags, dub voices and `VoiceCloneSampler` (which reads `speaker_turns`) then see them.

### Getting the type

- **The user picks it:** `VideoTypePicker`, through `allCases`.
- **The AI suggests it:**
  - The classifier prompt at `Analyzer.swift:633` / `:654` gets `talking_head`: "one person speaking straight to camera, under about 3 minutes". The `interview` line becomes "a press or Q&A clip with an interviewer".
  - The long-recording classifier line at `:1011` drops "talking-head".
  - `Analyzer.swift:2244` already parses through `VideoType(rawValue:)`; it also normalizes "talking head" and "talking-head".
  - `WizardEngine.swift:1609` lists the type.
- **`VideoTypePromptSheet`** (`:65`, the pre-analysis prompt): rows for videos under 3 minutes start on Talking Head instead of "Let analysis guess". The copy at `:24` is updated.

### Team Sync and tests

- **Team Sync.** `video_type` is free text. An older client reads `talking_head` as untyped and offers full analysis. This goes in the release notes.
- **Tests:** `AnalysisStepsTests`, `AnalysisCoverageTests` (re-typed after a run; transcript unusable), `VideoTypeTests`, `VIPRulesTests`.

## Phase 1: per-language transcript review

### Storage

A new table, `transcript_reviews`:

```
video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
transcription_key TEXT NOT NULL, language TEXT NOT NULL, is_translation INTEGER NOT NULL DEFAULT 0,
content_hash TEXT NOT NULL, reviewed_at REAL NOT NULL, reviewed_by TEXT,
PRIMARY KEY (video_id, transcription_key, language, is_translation)
```

- **Language key.** `language` is stored as the transcript rows store it. The original language is keyed by `is_translation = 0`, so "en-US" and an "en" translation never collide. Lookups for a dub target match translations by their short code and the original by base code.
- **The hash** is `TranscriptReview.hash(rows:)`, a SHA256 over portable fields only:
  - `(start_ms, end_ms, text)` with times rounded to whole milliseconds and rows sorted by `(start_ms, end_ms, text)`
  - never `id`, which is local to each Mac
  - So a review synced from another Mac still matches.
- **When a review counts.** A language is reviewed only while the hash matches. AI re-transcription, re-translation and DubTranslationGate rewrites therefore clear it with no hooks.
- **The user's own edits re-stamp the hash.** These are the edit paths:
  - `TranscriptSheet.apply`
  - `revert(_:)` and `revertAll()` (`:2723`, `:2740`)
  - Neo's `neoFixWord` (`AppStore+Neo.swift:206`)
  - Only the edited language is re-stamped. Translations that `enqueueAutoTranslation` (`:2703`) rewrites afterwards fall to "changed since review", which is correct.
- **Migrations.**
  - Bump `Database.schemaVersion` (57 → 58) so `migrateBrandSync` adds `sync_id` and the triggers.
  - Add a `SyncTable` entry with natural key `(video_id, transcription_key, language, is_translation)`.
  - Bump `SyncEngine.understoodSchemaVersion` and add a Supabase migration. The migration is additive, so it can reach the server before the release (schema gate since December 14, 2026).
- **Cleanup.** `deleteTranscriptionSets` (`Database+Transcripts.swift:118`) adds `transcript_reviews` to its table list.
- **Hashing happens on the `Database` actor.** `transcriptReviewState(videos:languages:)` returns `[videoID: [LanguageKey: ReviewState]]`. The states are `reviewed`, `changedSinceReview`, `notReviewed` and `missing`.
- **Refresh.** `AppStore.transcriptReviewsVersion` goes up on each change and each sync pull. Views that show review state include it in `.task(id:)`.

### UI (`Views/TranscriptSheet.swift`)

- **The language pills keep their visibility checkmark.** Review state is a separate small badge after the name: `checkmark.seal.fill` (green) when reviewed, a dot when not, and `exclamationmark` for "changed since review".
- **The header bar gets a "Review" menu button.** It is outside `editBar`, so it shows on a clean transcript. Its menu lists each present language with Mark Reviewed or Unmark, and the label sums up the state, e.g. "Reviewed 1 of 3".
  - It is disabled while `hasChanges`, with the help text "Apply your edits first".
  - Opened from the Generate alert, the sheet scrolls to and filters the language it was asked about.
- **`missingLanguages`** (`:50`) adds `projectLanguages.dub` and any languages passed in, so "Add translation" is offered for dub targets.
- **Sources** (`FileAnalysisSection.swift`): review state goes on a sub-line under the transcript row, in the same style as the `.outdated` sub-line (`:167`), e.g. "EN reviewed · ES not reviewed". It is not placed next to Edit…, where the inspector is too narrow.

## Phase 2: Generate in several languages

### 2a. Data

- **Options.** Every model gets the same Optional list field, keeping the old single field for decoding:
  - `WizardOptions.dubLanguages: [String]?`, with `effectiveDubLanguages`. Custom Codable sites: `WizardOptions.encode` (`WizardEngine.swift:48`), `init(from:)` (`WizardOptionsDecoding.swift:36`), `WizardStep2Options` (`WizardOptionsSteps.swift:176`, `:67`, `:313`, `:417`).
  - `MiniWizardSettings.dubLanguages: [String]?`. Sites: Codable (`:153`), `step2Options` (`:305`), `voiceCaptionLanguage` (`:327`), `defaults(profile:)` (`:483`), `remembered`/`remember` (`:543`, `:613`), and `MiniWizardMemory.Field` (`:16`).
  - The Full wizard gets `@AppStorage("wizard.dubLanguages")` (JSON) next to `wizard.dubLanguage` (`WizardView.swift:66`, `:1653`), plus `WizardView+Look.swift:30–47`, `:139`, and `wizardRunSummary` `:355`.
  - Recipes: the `dubLanguages` key in `RecipeFields` (`:34`), `RecipeOptions` (`:27–50`), `RecipeStarters.baseline` (`:69`), `RecipeDiff`, `WizardPresetBridge` (`:16–20`, `:81`, `:122–127`), `NeoSettings` (`:62`), `MiniWizardFlow` summaries (`:223`, `:237`, `:268`), and `AppStore+WizardPipeline.swift:510`.
- **Which languages.** When dub is turned on, the list defaults to the project's `ProjectLanguages.dub`, or else the profile's `dubLanguage`.
- **Pickers.**
  - A new `DubLanguagesPicker` is a multi-select menu with checkmarks and "Edit project languages…". It keeps the engine picker (Mac / Siri / ElevenLabs) and the per-language voice-readiness rows from `DubLanguagePicker` (`:26–122`). Its label is `lineLimit(1)` plus `fixedSize`.
  - It appears in the Full wizard, Express (`MiniSettingsCard.swift:183`) and Neo, which gets a new Dub toggle and picker. Neo has none today: `NeoLookPanel.swift:136` only shows a recipe's language.
  - `DubLanguagePicker` stays single-select for the Builder's `DubInspector`.
- **Outputs.**
  - `generated_videos` gets `language TEXT` and `language_group_id TEXT`. This is a local SQLite migration only, because `generated_videos` is not synced.
  - `WizardEngine.outputFile` (`:5572`) takes `language:` and inserts `-<lang>` before the duration. A run with dub off keeps today's names.
  - `ensureWizardTimeline` (`Database+Generated.swift:51`) puts the language in `sourceRunID`, so the three renders don't overwrite one saved timeline.

### 2b. Rendering

**Where.** The language loop lives in `WizardEngine`, around `makeReel` → `renderSelection` → `assemble` (`:2889`, `:4297`), and in the `run` path. It does not live in `runWizard` or `generateWizardBatch`, which never call `prepareAssembly`. `LanguageTarget` is `.native` or `.dub(code)`.

**Per reel, once, before the loop**

- **Plan.** The clips and plan are computed once.
- **Shared preparation.** These are hoisted out of `renderSelection` and shared by every language: `brollCache` (`:3214`), resolved `fixedOverlayTexts` (`OverlayWords.rendered`, `:4644`), `detectContentBoxes`, and `markPlannedStrikes`. Without this, each language asks the AI again and gets different B-roll and a different title.
- **Filler cuts.** `removeFillerWords` is off whenever any dub target is in the run (`:3154` already turns it off for a dub). All siblings then share the same cuts and duration. The run summary says "Filler cuts are off because this run includes a dub".
- **Overlay text in dubs.**
  - Each dub target translates the dynamic fixed-overlay texts. This is one short call per language, cached with the dub translation, and shown in Dub Review.
  - A recipe key `overlayTextLanguage` ("translate" | "original", nil = translate) keeps the original instead.
- **Dub review, before any render.**
  - A pre-pass prepares dub lines for every chosen dub language with `DubPreparation.prepare`. Lines that `DubAcceptance.covers` already accepts are skipped.
  - If any lines remain, the multi-language review opens once.
  - The per-render `prepareAssembly` then runs with `reviewsDub: false`, trusting `DubAcceptance` and the reviewed lines.
- **The review refactor this needs.**
  - `DubReview` and `DubReviewSheet` hold `[language: DubPreparation.Prepared]` with a language switcher at the top.
  - Each language keeps its own voices, credit estimate and `updateJobID`.
  - The store's dub-review state becomes keyed by language.
  - This is the largest single piece of phase 2.

**The loop**

- **Copying options.** Each target copies the options with `dubLanguage = code` (or nil) and **`dubLanguages = nil`**, so `effectiveDubLanguages` never leaks the list into a single render.
- **Order and failure.** Native renders first. A failed language is logged, and the rest continue.
- **Status.** The status row reads "Generating 2 of 3: Spanish". Stop cancels the rest, and finished languages are kept.
- **After the render, once per reel:**
  - `finishReel` runs its critique and reel traits once, on the native output, and copies the results to its siblings.
  - The Instagram post text is written once and then translated for each dub output.
- **Comparisons.** `queueComparisons` (`AppStore+Wizard.swift:831`) skips language siblings, so `wizard_preferences` never records one as "rejected".
- **Neo.** `NeoReelRequest` carries `targets: [LanguageTarget]`, so a queued "Generate Next" keeps its languages.

### 2c. The split Generate button

- **The component.** `SplitActionButton(title:, icon:, controlSize:, fullWidth:, menu:, action:)` is generalised from `AnalyzeStepsButton`, which is rebuilt on it with no visible change.
  - The Full wizard uses it at `.large` with an icon and `⌘↩`.
  - Neo uses `fullWidth` in `NeoMakeBar`.
  - Express uses its existing size.
- **With dub off:** a plain Generate button.
- **With dub on:**
  - **Main part:** "Generate · 3 languages", or "Generate 6 Videos · 3 languages" when a batch makes several reels.
  - **Menu:** one item per language, each with its review state in the item itself. Examples: "English (original)" with a seal symbol; "Spanish — not reviewed"; "Arabic — not translated yet". There is no "Choose…": the Dub picker already sets the list.
- **Where it goes:**
  - **Full wizard:** the `.renderKept` route, and the `.start` route only on its direct-render branch (`!needsFootageProposal && sources != .podcastRecording`). "Find footage" and "Find highlights" stay plain.
  - **Express:** `MiniGeneratePanel.swift:36`.
  - **Neo:** `NeoReelColumn.swift:186`, with "Generate Next" using the same split.
  - **Sources:** the one-click button (phase 3c).
- **Preview and Open in Editor** stay single-language and use the first dub language when dub is on.

### 2d. The unreviewed-transcript alert

- **When it runs.** Before Generate, the app reads `transcriptReviewState` off the main actor for the reel's videos and chosen languages. Only languages whose text reaches the output count:
  - the original, when captions are on or any dub is chosen
  - each dub language's translation
- **What it lists.**
  - **One video:** a line per language, e.g. "English: reviewed · Spanish: changed since review · Arabic: not translated yet".
  - **Several videos:** grouped by language, with up to 5 unreviewed video names under each and "and N more".
- **Copy.** "Captions and dubs will use the AI's wording as is. You can still check voices and timing in Dub Review."
- **Buttons:**
  - **Review Transcripts…** opens `TranscriptSheet` on the first unreviewed (video, language), with that language's Add translation available. The Generate request (targets and route) is kept. When the sheet closes with every listed language reviewed, a bar in the generate panel reads "Transcripts reviewed. Generate now?" and offers **Generate**.
  - **Generate Anyway**
  - **Cancel**
- **Turning it off:**
  - The profile default lives in `ProfileEditingDefaults.warnUnreviewedTranscripts: Bool?` (nil = on). It syncs through `editing`, and the toggle is in Settings › Languages.
  - The alert's "Don't warn for this project" checkbox goes in `ProjectUIState.skipUnreviewedTranscriptWarning: Bool?`. It is local to each Mac, because it is a personal choice.

### 2e. Outputs (`LibraryView`)

- A language group shows as one card with chips (EN · ES · AR).
- **Clicking a chip selects that language on the card.** Play, Share, Copy Caption, Review, Publish, Open in Builder and Delete then act on it.
- **Delete** asks whether to delete "this language" or "all languages".
- `OutputFolders`, the header counts, `ExportsAssistant` and `driveSelection` count files, not cards.
- This is new UI: hook variants (`variant_group_id`) are not collapsed today.

## Phase 3: the Talking Head recipe and its look

### 3a. Caption features (`CaptionStyle`, `BrandProfile.swift:363`)

**General rules**

- Both new properties are Optional.
- They are added to the custom `init(from:)` (`:559`), the CodingKeys, and `CaptionRenderer.ResolvedStates` (`:41`), which caches the resolved style to avoid Debug stack overflows.
- `glowIn` is not used: it only applies to emphasis words and would exceed `inputLimit = 300`. The glow comes from `TextDecor.shadowStyle: "glow"`.

**`minorWordScale: Double?`** (0.4–1.0, nil = 1)

- **Classifier.** `CaptionRowFit.smallWords(in:language:)` (`:58`) becomes `CaptionMinorWords`, with pronouns added and per-language override lists. Line wrapping and scaling then share one classifier.
- **Computed once per page** in `CaptionOverlayPlan`, next to `emphasis`, and stored as `minorWords` on `Raster`, which is part of its `Hashable` key.
- **The renderer reads it** in `render`, `rowCount(for:)` (`:482`) and `ownSlots` (`:560`), including when emphasis is empty.
- **Emphasis wins** over minor.

**`phraseLayout: String?`** ("steady" | "varied")

- **Where.** It is scheduled in `CaptionOverlayPlan.plan` (`:107`, which indexes pages globally), not in `pages(...)`.
- **What each page gets:**
  - a `TextDecor.alignment` (`leading` / `center` / `trailing`) on `Raster`
  - a matching `CustomPosition (x, y)` so the box moves, not just the lines inside it
  - from a seeded rotation that never repeats a pair twice in a row
- **Avoiding the title.** `CaptionPhraseLayout.schedule(pages:, bands:)` receives the time and y-range of each active fixed overlay. It picks only the height slots (0.50 / 0.57 / 0.64) that are clear of a band. While the title at 0.62–0.72 is on screen, only 0.50 qualifies.
- **`staticPages` (`:253`)** merges only adjacent spans with the same position, so non-adjacent pages are never joined.
- **Tests:** `CaptionPhraseLayoutTests`, `CaptionMinorWordsTests`.

**Editor.** The caption style editor gets "Small connecting words" (a slider) and "Move each phrase" (a toggle) in its Layout group. Its live preview draws both. The view file is located when the work starts.

### 3b. Built-in assets

- **Caption style "Talking Head"** has a fixed id, `CaptionPresets.talkingHeadID`. `BrandProfile.captionStyle(id:)`, `RecipeFields.names(profile:)` and `CaptionStylePicker` resolve it before it is copied into `profile.captionStyles`. Today `CaptionPresets` makes a new `UUID()` every time.
  - Its settings:
    - sans, black weight
    - word reveal with fixed layout, two lines, at most 6 words per page
    - `highlight: color`, `#e0201b`, `highlightHold`
    - `shadowStyle: glow` in white at 0.6
    - `minorWordScale: 0.6`, `phraseLayout: varied`, middle position
- **Built-in overlay templates are new.**
  - `OverlayTemplateStore.builtIn` is merged into `list()` and `composition(named:)`. Built-ins cannot be deleted or renamed and show `BuiltInBadge`.
  - Templates are keyed by name, case-insensitive.
  - **"Talking Head Title":**
    - one dynamic slot, condensed sans, all caps, white with a soft shadow
    - `yFrac` 0.67, centered, width 0.86
    - fade in and out, 0–3.5 s
- **Slot hints.** `TextOverlayItem` gets `hint: String?`. `OverlayTextFill.prompt`, `OverlayWords.infer` and `AppStore.inferOverlayTexts` pass `slotHints: [String?]` alongside the existing `hints`, which are earlier typed text. The title slot's hint reads "a 3–7 word all-caps hook that names who and the stake, from what is said".
- **Starter recipe "Talking Head · Captions + Title"** (`kind: "Talking head"`):
  - whole clip, `trimEdges` on
  - filler cut off, no B-roll, music, name tags, watermark or transitions
  - captions on with `talkingHeadID`
  - fixed overlay on with "Talking Head Title"
  - `fixedOverlayAvoidOverlap = false`: captions avoid the title, never the other way round
  - framing `centerStage`
  - `menuSections` and `baseline` gain `fixedOverlayEnabled`, `captionStyleID`, `dubLanguages`, `trimEdges` and `overlayTextLanguage`
- **`trimEdges`** is a pure `TalkingHeadRange.trimmed(duration:words:)`. Silence before the first word and after the last is cut, keeping 0.15 s and cutting at most 0.6 s each side, using word timings.
  - It applies when the draft or pick is seeded, so the trim is visible and `overlayStart = 0` lines up with the trimmed audio.
  - Sources one-click applies the same helper.
- **Tying a recipe to a type.** `VideoRecipes.kind(for: VideoType)` maps `talkingHead` → "Talking head" and the other types to their own kinds.
  - `RecipeShelf` (Express and Full) and `NeoRecipeSheet` list matching recipes first under "For this video".
  - A Talking Head video with no recipe in use defaults to the newest "Talking head" recipe in the profile.
  - When there is none, the recipe button reads **Add Talking Head Recipe**, which calls `addStarterRecipe(named:)`. Starters are never seeded on their own.

### 3c. Making the video

**Scenes.** The engine resolves each `WizardPlanClip.sceneID` and throws "Footage changed" if a scene is missing (`WizardEngine.swift:3063`). Talking Head takes use the synthetic whole-video scene that Neo and Express transcript picks already create. Before coding, check `neoTake` and the Express transcript-pick path and reuse the same function.

**Neo**

- A Talking Head video with **no saved draft** gets the trimmed whole video as one `NeoClip`. A draft the user cleared stays empty (`AppStore+Neo.swift:83`).
- `neoApply` and content load call `OverlayWords.infer` when the recipe's fixed overlay has an empty dynamic slot, so the title arrives on its own.
- **Headline and overlay words have one source.** When `fixedOverlayEnabled` is on, Neo's Headline row edits fixed-overlay text slot 1 and the overlay-words block hides slot 1. Today `NeoSettings.swift:80` overwrites slot 1 with the headline.
- Neo also gets the Dub toggle and picker, and the split Generate button.

**Express**

- A Talking Head source gets one pick: the trimmed whole clip. Question finding and highlight search do not run.
- The overlay text rows show the title.

**Sources one-click**

- **The button.** A Talking Head file's card and inspector show a visible **Make Talking Head** button. It is the split button when the profile's dub is on. Before there is a transcript it reads **Transcribe**.
- **The alert runs first,** on the main actor, before the job starts.
- **Then one AppJob, "Talking Head: <file>":**
  1. Resolve the title once (AI, or the recipe text).
  2. Render each language.
  - The job awaits the engine's render directly. It does not call fire-and-forget `generateWizardBatch`, which leaves its own `wizardTask` untracked and quietly returns while `isWizardRunning`.
  - It refuses to start while a wizard render is running ("Wait for the current Generate").
  - Stop cancels it.
- **The recipe.** It uses the profile's Talking Head recipe, or the starter in memory when the profile has none.
- **When it finishes,** the job row shows the title it used and **Open in Neo**. Neo opens with the same title, because it is saved on the generated record and as Neo's overlay text.
- **Project.** It uses the active project. In the Inbox it asks for one first, as other generates do.

**Full wizard.** Loading the recipe applies its settings. A Talking Head video is planned as one pinned whole-clip moment. This is low priority.

## Phase 4: Fill with AI for the fixed overlay

### Scope

- **The fields** are the Fixed Overlay fields, which are the same in Full, Express and Neo: on/off, template, texts 1…N, start, duration, position.
- **Full-only extra.** The Full wizard also lists its per-clip overlay fields (style, animation, placement), but only when per-clip overlays are on.
- **Not included:** Branding and watermark.

### Placement

- **Fill with AI…** (`sparkles`, `.borderlessHover`) sits in the Fixed Overlay header row in all three forms:
  - Full: `WizardView+Look.swift:449`
  - Express: `MiniOverlayRows`
  - Neo: its own overlay block, `NeoLookPanel.swift:103`
- It shows even when Fixed Overlay is off.
- The existing **Fill from Video** stays on the text rows as a one-click fill. Its help text says "Fill with AI… can also pick the template, timing and position".

### The panel

**Container.** The panel is an anchored popover with `interactiveDismissDisabled` while a call is running or a proposal is showing. A stray click does not close it or lose the prompt; Cancel and Close are explicit. The field lists are in a `ScrollView` capped at 380 pt. The popover is 440 pt wide.

**Step 1, choose**

- Header: "Fill with AI" and "Pick what the AI should fill. Nothing changes until you apply."
- **Field checklist:** label plus current value on one line. Fields that are empty or default start ticked. Quick picks: Empty · All · None.
- **Prompt:** 3 lines, placeholder "Optional: what are you after? e.g. 'punchy, name the fighter, under 5 words'".
- **Context line:**
  - "Uses: transcript of <video>, the <recipe> recipe, your brand."
  - With several videos: "Uses: transcripts of 4 videos (first 2,500 words), …".
  - With no transcript: "No transcript. Using your prompt and brand." This blocks Propose only when the prompt is also empty.
- **Propose** (⌘↩) is disabled when nothing is ticked.

**Working.** A spinner, "Asking <model>…" and **Cancel**. It is one call with a 30 s timeout and 2 attempts, and is not an AppJob, as with `.overlayText`.

**Step 2, review**

- **Each field is one row:**
  - first line: checkbox, label, and the model's reason in an info button
  - second line: `current → proposed`, using the full width
  - Proposed text can be edited in place.
- **Fixed Overlay off.** When applying fixed-overlay fields would turn Fixed Overlay on, the first row reads "Fixed overlay: Off → On", ticked and locked to the other rows.
- **Untouched fields.** A field the model left alone reads "No change suggested" and is unticked.
- **Footer:** Back (keeps the ticks and prompt) · Try Again · **Apply**.

**Apply**

- Apply is one write per host: `@AppStorage` keys (Full), `MiniWizardSettings` (Express), `NeoSettings` (Neo). The template and texts are written together, so the `.onAppear` count reset in `MiniOverlayRows` (`:229`) does not fire.
- It registers one `undoManager` step holding before and after snapshots. `MiniUndo` only covers picks, and the Full form has no undo yet.
- The changed rows flash the accent briefly; with reduced motion there is no flash.
- **Errors** appear inline with Try Again.

### Service

- **`AITask.overlayFill = "overlay_fill"`.** `AICatalog` gets the label "Overlay fill", default claude, and the `overlay_text` chain. It is added to `configurable`.
- **`Services/Overlays/OverlayFormFill.swift`** is a `nonisolated enum`. The store collects transcripts on the Database actor and builds the prompt off the main actor.
  - **`prompt(fields:current:context:userPrompt:)`.** It sends each field's key, label, kind and allowed values; a transcript excerpt of at most 2,500 words, weighted to the start; the video type; the recipe; the brand; and the slot hints.
  - **`parse(_:fields:)`.** It reads `{"fields":{"<key>":{"value":…,"reason":"…"}}}` and validates each value with the `AssistantSetting` kinds plus `.seconds(range)`. The template must be an existing template name (case-insensitive). Invalid values become "No change suggested".
- **`OverlayFieldCatalog`** maps each field to each host's storage and reuses the `RecipeFields` `.overlays` labels.
- **Tests:** `OverlayFormFillTests`: only ticked fields are sent; out-of-range and wrong-type values are rejected; text is capped; the template name must exist; and a prompt-only fill works with no transcript.

## Order and size

| Phase | What | Size |
| --- | --- | --- |
| 0 | Video type, transcript-only analysis, default speaker | small–medium |
| 1 | Transcript review per language (with sync migration) | medium |
| 3a/3b | Caption features, built-in style and template, slot hints, starter | medium–large |
| 3c | Neo / Express / Sources one-click | medium |
| 2 | Multi-language Generate, dub review refactor, alert, outputs cards | large |
| 4 | Fill with AI | medium |

The order is 0 → 1 → 3 → 2 → 4. A Talking Head reel can be made and checked in one language before the language fan-out goes in. Phase 4 is independent of the others.

## Verification

- Compile after each phase with `build-for-testing` in Debug into `build-debug`.
- Drive a scratch instance (`-ClipBuilderNoKeychain YES`, `-ClipBuilderDataFolder <scratch>/data`) with a copy of `IMG_5774.mov`:
  1. **Type and transcript.**
     - Set the type to Talking Head: only Transcribe runs, and coverage says up to date.
     - Mark English reviewed, edit a line, and check that it stays reviewed.
     - Re-transcribe and check that the review clears.
  2. **Recipe in Neo.** Add the Talking Head Recipe in Neo. The trimmed whole clip should be drafted and the title proposed. Generate.
  3. **Look.** Compare frames at 1, 3, 6 and 10 s with the reference: the title band, the red current word, small minor words, alignment changing between phrases, and captions above the title until 3.5 s.
  4. **Languages.**
     - Turn on dub with Spanish and Arabic.
     - The alert should list the languages and let you review and come back.
     - Dub Review should open once with a language switcher.
     - Generate · 3 languages should give three `-xx` files and one card with chips. Each title should be translated.
     - The menu's "Spanish" item should render one file.
  5. **Sources one-click.** It should run as a status-bar job with Stop and show Open in Neo when done.
  6. **Fill with AI in Express.** Tick Text 1 and Duration, add the prompt "under 5 words", Propose, untick Duration, Apply, then press ⌘Z once.
- **State on disk:**
  - `generated_videos.language` and `language_group_id`
  - `transcript_reviews` hashes compared on a second scratch profile after a sync
  - the output file names
- New tests run in `scripts/release.sh`.

## Decisions taken from Neon's review (the user can overrule)

1. **One-click Sources** renders straight away with the AI title. The title is kept on the output, and Open in Neo edits it.
2. **The alert** groups by language and names up to 5 videos under each.
3. **No "Choose…"** in the Generate menu. "All" and single languages are enough, because the Dub picker sets the list.
4. **Filler cuts are off** for a run that includes any dub, so the language versions match.
5. **Dubs translate the title** by default. A recipe setting keeps the original.
6. **Fill with AI covers the Fixed Overlay fields.** The Full wizard adds its per-clip fields; branding is left out.
