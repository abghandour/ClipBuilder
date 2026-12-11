# Neo: a third AI Wizard tab

Date: December 10, 2026. Status: in progress. The user said yes to building it
and to the Preview still. Phases 0-2 built and checked live; 3-5 in part (see Progress). Uncommitted.

## Goal

Add a tab called **Neo** to the AI Wizard, so the tabs read **Neo, Express, Full**.
Neo does Express's job (one source video to one reel) on the redesigned single
screen. **Express and Full do not change**, in looks, behaviour or saved data.

Mockups: `build-debug/review/express-redesign/claude/v5/screenshots/` (17 screens,
`v5/gen.py` + `v5/render.sh` rebuild them). They are git-ignored.

## Progress (December 10, 2026)

Built and checked live on a scratch copy: the tab, the transcript (click selects one
word, drag adds a clip, trims, Undo, saved across a relaunch), questions and fight
moments to add, recipe picker, look switches, the Preview still, Generate, Generate
Next, Rough Cut and its Apply, Builder, the finished reel, fixing a word, a 1100 x 720
window. Express and Full files are untouched.

Not built yet:

- Phase 1: the transcript grouped by question, unsure words underlined in place (there
  is an "N unsure" button instead).
- Phase 3: B-roll over a clip, clicking the Preview to change something, a Safe Area
  switch. Preview does not draw a typed headline.
- Phase 4: All Strikes, the excitement curve, both-fighters filter, slow motion, flash,
  Draw. Moments can be found and added.
- Phase 5: Find File and Generate Without It, keyboard word selection, the critique.

Built but not seen working: a headline, music (the scratch copy has no music files),
the unsure button, changing a speaker, Stop, removing a queued reel, posting, and
whether the same reel in Express still comes out identical. The new tests compile but
have not run.

## The boundary

### Files that may not change

- `Views/MiniWizardView.swift` and every `Views/Mini*.swift`
- `Views/WizardView*.swift`, `Views/Wizard/*`, `Views/RangeReview*.swift`
- `Views/Recipes/RecipeShelf.swift`, `Views/Recipes/RecipesView.swift`
- `App/AppStore+Mini*.swift`, `Services/Wizard/Mini*.swift`
- `Services/WizardEngine.swift`, `Services/MultitrackRenderer.swift`

After every phase `git diff --stat` must show none of them. Known Express faults
(the false "Pause on contact" change, music dropped on interviews, no headline)
stay as they are. Neo avoids them by not using that code.

### Shared code that gets a small addition

| File | Addition | Why Express and Full are unaffected |
| --- | --- | --- |
| `Services/Wizard/WizardMode.swift` | `case neo`, first in the list; label "Neo" | Raw values `express` and `full` stay; a profile with no remembered tab still opens Express |
| `Views/WizardHostView.swift` | one branch showing `NeoWizardView`; `askAI(WizardAssistant())` stays on the other two only | Their branches are untouched |
| `App/AppStore.swift` | one stored `neo: NeoModel`; `WizardRunResults.Source.neo` | No existing property changes |
| `App/AppStore+WizardBatch.swift` | an optional recipe, rough-cut owner and results handler, all defaulting to today's behaviour | Existing callers pass nothing new |
| `Views/RoughCutReviewSheet.swift` | a Neo branch in `send` | Today's test is Express or else Full, so a Neo rough cut would land in Full |
| `Data/Database.swift` | one new local table, `neo_reels` | No existing table changes |
| `ClipBuilderTests/.../WizardModeTests.swift` | expects three modes | Test only |
| `Data/Database+WizardSelections.swift` | Full's list and its "Selection N" count skip rows tagged `neo:` | No other row has that tag |
| `Services/Assistants/WizardAssistant.swift` | a `.neo` answer in its switch | Never reached: Neo shows no Ask AI |

`WizardAssistant` reads the mode as "Express, or else Full". In Neo it would act on
Full's settings, so Neo has no Ask AI until it gets its own assistant (later work).

### Data

| Kept apart | How |
| --- | --- |
| Words and moments chosen | New table `neo_reels` (the clips as JSON). Never `transcript_picks`, `fight_picks` or `express_reel_items` |
| Settings, recipe, last video, pane widths, reading position | `neo.<profile>.*` defaults. Never `mini.*` or `wizard.*` |
| Saved selections | The renderer re-reads its take from the database, so Neo saves one `wizard_selections` row per reel, tagged `neo:<id>`. Full's list skips those. Not synced |
| Highlight history | Neo passes no `WizardHighlightCapture`, so neither history bar grows |
| Results window | Neo shows its reel inline, so the results sheet never opens over Express or Full |

The table stays on this Mac. It is not in `SyncTable`, so there is **no Supabase
migration** and no sync version change.

Two things are shared on purpose:

- **The footage itself.** Transcripts, speaker names and scenes belong to the video.
  A word fixed in Neo is fixed in Express too, as it is today between pages.
- **The renderer.** It makes one reel at a time (`isWizardRunning`). While Neo
  renders, Express and Full show a run in progress, and the reverse.

## Decisions

1. **First-time tab.** Express stays the default; the last tab used is remembered.
2. **Nothing is chosen at the start.** Suggestions are labelled, never added.
3. **Clicking a word** selects exactly that word and moves the recording to it; Space
   plays from there. This keeps the user's November 4 rule; the mockups' footer
   ("Click a word: play from it") is wrong and loses.
4. **Dragging across words adds a clip** on release. Esc cancels, Undo removes it.
5. **The middle column** opens on Recording: the original picture, uncropped. A
   Preview switch shows a *still* of the finished look. The November 6 rule names the
   Express and Full columns, which keep it. The user said yes.
6. **One noun each:** recipe, reel, clip. Hammer icon for Builder.
7. **Recipes apply at once**, with Undo. Neo has its own settings type
   (`NeoSettings`) that builds `WizardOptions` directly, so a recipe's music,
   headline and length survive.

## Phases

Each phase ends with a Debug `build-for-testing` and a live check on a scratch copy.
Tests are written with each phase and run at release.

### Phase 0: prove the renderer takes Neo's clips

Result: in-memory takes are refused, so Neo saves a tagged row (see Data).

Build a `WizardSelectionTake` in memory and render one reel through
`generateWizardBatch` with no `wizard_selections` row. Check that `makeReel`,
reports and "Open in Builder" accept a take with no database id. If they do not,
store takes in Neo tables and adapt at that boundary. Nothing visible ships.

### Phase 1: the tab and the transcript

- `WizardMode.neo`, the host branch, `NeoModel`, `NeoWizardView`, the two tables.
- Video picker; transcript grouped by question; Transcript / Questions switch; search.
- Drag to add, numbered clips, trim handles and keys, reorder, remove, Undo and Redo.
- Doubtful words underlined (`TranscriptWordRules.doubts`) with a count; fix a word,
  keep it as heard, or change the speaker for a word or a whole turn.
- Recording column with the question list under it.
- **Done when:** a three-clip reel can be put together, survives a relaunch, and
  Express shows no trace of it.

### Phase 2: generate

- The reel list, the length against the recipe's target, Generate, Rough Cut, Builder.
- Runs as an `AppJobs` job with Stop. Generate Next queues a second reel; the queued
  reel can be removed; it waits if Express or Full is rendering.
- Finished reel inline: watch, Instagram caption, Post, Change This Reel, rate.
- The draft reel is kept while a finished one is watched.
- **Done when:** two reels from one interview are made back to back.

### Phase 3: the look

- Recipe picker with posters, headline, captions, name tags, music, logo, end card.
- Preview still with click-to-change, Safe Area, Play Clips (sound of the cut).
- "Changed from the recipe" with Revert, Update Recipe and Save as New.
- B-roll over a clip: pick, suggest, remove.
- **Done when:** the Peace Grappler recipes render with their music and headlines.

### Phase 4: fights

- Moments and All Strikes lists, the excitement curve, both-fighters filter.
- Add, slow motion and flash per strike, Draw (the telestrator), trim.
- **Done when:** a three-moment fight reel renders.

### Phase 5: trouble and polish

- Missing files found before Generate, with Find File and Generate Without It.
- Render failed, disk full (checked before starting), transcript stopped part-way.
- Help, keyboard word selection, VoiceOver labels, narrow widths.
- Impeccable critique and a Neon review of the diff, if the user asks or at release.

## How we know Express and Full did not change

1. The file list above is clean in `git diff --stat`.
2. On a scratch copy, before and after: the same video, the same clips and the same
   recipe in Express give the same reel (timing, audio, per-frame SSIM).
3. After making reels in Neo: `transcript_picks`, `fight_picks`,
   `express_reel_items`, `wizard_selections`, `wizard_highlights` and every `mini.*`
   and `wizard.*` default are unchanged, apart from the remembered tab.
4. Express and Full open, choose, preview and generate as before.

## Not in this plan

Any change to Express or Full, removing either, Ask AI in Neo, Team Sync for Neo's
drafts, Recipes' "Use in Neo" button, and several source videos in one reel.

## Risks

- **Two transcripts to maintain.** Neo's is new code beside Express's, because
  Express's view cannot be edited. It reuses the pure rules (words, doubts, trims).
- **Phase 0 may fail.** The renderer was written for saved takes.
- **Fixing words is shared.** Editing in Neo invalidates Express's loaded transcript,
  through the same route other pages use today; check it refreshes.
