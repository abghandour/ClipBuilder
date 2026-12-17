# Nano: quick B-roll from the transcript

2026-12-16. Status: implemented and checked live 2026-12-16 (uncommitted). Nano only for now.
Mockups: `build-debug/review/express-redesign/claude/qbroll/screenshots/` (generator `qbroll/gen.py`, rendered with the Nano mockup kit).

## What the user asked for

On Nano's Transcript step, the user places B-roll over the reel's words. They choose the
words, pick a scene from B-roll, Scenes or Sources in a modal, adjust which part plays
and for how long, and confirm. The B-roll then belongs to the reel and is in the final
video. Any selection of kept words can add a B-roll, and clicking a B-roll's words
edits or removes it.

## Decisions

1. **Nano only.** Express keeps its B-roll card, and Full is untouched (user, 2026-12-16).
2. **Length is free, and the highlight follows** (user, 2026-12-16). The length starts as
   the selection's length. Making it longer or shorter moves only the end, and the
   coloured underline grows or shrinks to the words it covers, snapped to word ends. It
   stops at the end of its passage (the reel cuts there), at the next B-roll's start, and
   at the end of the scene or video. The minimum is 0.5 s.
3. **No AI.** Search is plain text over scene names, tags, people and file names, as in
   Express's picker. The October 25 rule still applies: AI-matched B-roll was rejected.
4. **B-roll covers the whole picture.** The speaker's audio continues and the B-roll's
   own sound is muted. Captions, title, name tags and logo stay on top. This is Express's
   rendering rule, reused as it is.
5. **Only kept words.** A B-roll can only lie on words in the reel (Nano's passages). It
   starts on its first word.

## Interaction (screenshots)

| Screen | What it shows |
| --- | --- |
| `01-add-mode` | **Add B-roll** button in the transcript toolbar. Pressed, it becomes "Adding B-roll" and shows a band: "Drag over kept words to place a B-roll". Words outside the reel dim. A drag over kept words opens the modal on release. Esc or the button again turns the mode off. |
| `02-selection-actions` | Outside the mode, a drag over **kept** words selects them without changing the reel and shows an action bar: length and word count, **Add B-roll…**, Remove from Reel, Play. A drag over words outside the reel still adds them, as today. |
| `03-picker` | Modal, step 1 **Pick**. The header quotes the words, speaker and length. Three tabs: **B-roll** (scenes tagged `b-roll`, the default), **Scenes** (every active analyzed scene) and **Sources** (whole videos). Search field (this project only). Scenes already used in this reel show their B-roll chip. Return goes to Next. |
| `03b-picker-search` | Search narrows results live (off the main actor, like `MiniBRollLibrary.search`). |
| `03c-picker-empty` | No scene is marked B-roll: **Show All Scenes** (switches to the Scenes tab) and **Open Scenes**. |
| `04-adjust` | Step 2 **Adjust**. Left: a 9:16 preview of the reel at that moment, with the recipe's captions and logo on top. Play runs it with the speaker's voice, never automatically. Right: the scene and **Change Scene**. **Part of the scene** is a filmstrip with a yellow window: drag it to choose what plays, drag its edges to change the length. **Length** is a stepper plus **Match Words**. A coverage line shows the words the B-roll covers, with any words added beyond the selection dotted, and a note on where it starts and stops. **Add B-roll** (⌘↩) confirms. |
| `05-added` | Back on the transcript. A coloured chip (B1, B2…) sits on the first word and the covered words are underlined in that B-roll's colour. The reel column lists each B-roll under its passage (thumbnail ringed in its colour, name, words, length, ✕). The header tag reads "N B-rolls". The footer reads "3 passages, 0:33, 2 B-rolls." |
| `06-edit-remove` | A click on coloured words opens a popover: thumbnail, range in the scene, **Edit…** (the modal on Adjust), **Change Scene…** (the modal on Pick, keeping timing) and Remove (trash). The ✕ in the reel column also removes. |

Every action has a visible control: the toolbar button, the action bar, the popover and
the reel column. A right-click on a selection only repeats them. Borderless buttons use
`.borderlessHover`, and toolbar text is `lineLimit(1)` + `fixedSize`.

The modal is a sheet. It does no long work: thumbnails and filmstrip frames load
asynchronously through the existing thumbnail cache, and nothing renders inside it.

## Data

- `NanoClip.brollCuts: [BRollCut]?` (new and Optional, so older `neo_reels.clips_json`
  still decodes). Times are on the source clock, like Express's cuts.
  `NanoDraft`'s Undo and Redo cover B-roll for free, because the stack holds whole
  `[NanoClip]`.
- `BRollCut` gains two Optional fields for a **Sources** pick, a whole video with no
  scene: `videoID: Int64?` and `videoStart: Double?`. When `videoID` is set, `sceneID`
  is 0 and `sceneOffset` is unused. The 6-colour palette index is derived from order;
  nothing extra is stored.
- Passage edits keep B-rolls consistent through one pure function,
  `NanoBRollRules.reconcile(clips:words:)`:
  - Trimming a passage clamps its B-rolls to the new range.
  - A B-roll whose first word is no longer kept is dropped.
  - Removing a passage removes its B-rolls.
  - Merging passages keeps each B-roll on its own words.
  - Overlaps are cut at the later B-roll's start.

## Render

`Database.nanoPlan` copies each clip's `brollCuts` onto its `WizardPlanClip`, and
`nanoOptions` sets `manualBRoll = true` and `useBRoll = true` when any clip has a cut.
From there the existing path does the work: `WizardEngine` wraps those clips and
`MiniBRollTimeline` / `BRollCutMapping` place each cut full frame on its first word. The
only new render code is mapping a Sources cut (`videoID`) to a timeline clip on that
video's path. Preview's rough cut uses the same plan, so it shows the B-roll too.

**Open In** (Nano › Builder / Express / Full) carries the cuts wherever the destination
reads the plan's `brollCuts`. Builder and Express pick them up from the plan; Full's copy
is a saved take and keeps them. Phase 4 verifies each path. A path that cannot show them
gets a line in its Open In notice.

## Phases

1. **Model and rules.** `NanoClip.brollCuts` and the Optional `BRollCut` source fields.
   `NanoBRollRules`:
   - place (start on the first word, default length, caps);
   - resize (word-snapped, with the stops);
   - slide (window inside the scene);
   - reconcile (passage edits).
   Store actions on `AppStore+Nano` (`nanoAddBRoll`, `nanoUpdateBRoll`,
   `nanoRemoveBRoll`) go through `nanoEdit`, so they get Undo and draft saves.
   Tests for the rules and for decoding old drafts.
2. **Render.** `nanoPlan` carries the cuts, the options flags are set, and Sources cuts
   are mapped. Test: a Nano request with a cut renders a full-frame clip starting on its
   word's reel time, with the speech kept and the B-roll muted. Compare by timing and
   audio, not bytes.
3. **Transcript.** Add B-roll toggle and band. Kept-word drag shows the action bar.
   Coloured underline and chip per B-roll. Click opens the popover. Reel column rows and
   the header tag. Footer count. Esc handling.
4. **Modal.** `NanoBRollSheet`:
   - Pick: three tabs, search and scope, built on `MiniBRollLibrary` plus a Sources
     catalog.
   - Adjust: preview, filmstrip window, length stepper, Match Words, coverage line.
   - Opens on Adjust for Edit, and on Pick for Change Scene.
   - Open In checks.
5. **Live check.** Drive a scratch instance by pid: add, resize, slide, change scene,
   remove, Undo, then Generate. Verify on disk (the `neo_reels` JSON and the rendered
   reel's frames at the B-roll's time).

## Out of scope

- Express and Full.
- AI suggestions.
- B-roll audio mixing.
- Split-screen or picture-in-picture B-roll.
- B-roll spanning two passages.

## Settled 2026-12-16

- The action bar keeps **Remove from Reel**.
- The picker lists only this project: Sources are the project's videos and Scenes the
  project's scenes. There is no scope menu.
