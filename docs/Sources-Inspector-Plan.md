# Sources Inspector Plan: file summary, redo per step, File Details

Date: 2026-12-03. Status: accepted by the user 2026-12-03 ("write the plan and implement it"). Phases 1 to 4 built and compiling, uncommitted; the new rule tests pass; nothing has been run in the app by Claude. Second pass the same day: Fight Research tab, plain-text location facts, and fixes from a design critique (see HANDOFF.md for what the critique left open).

Mockup: https://claude.ai/artifact/8iqxZ9hv3EoX8oYRLU2YfU

## What the user asked for

The right column of Sources should say as much as it can about the selected file, above all what was processed and what is missing (were people detected, who is in it, is there a transcript), and offer one button that opens a window with the full detail in tabs (fight statistics, transcript, and so on).

## Decisions (user, 2026-12-03)

1. The inspector leads with an Analysis checklist: one row per step, each with its state, its result and its own action.
2. Highlight, Pause on impact and Mark strikes leave the inspector and live in the File Details Fight tab.
3. Every finished step has a redo button. Redo always asks first and always lets the user change the model.
4. The model picked for a redo sticks for that file. Other files keep the default.
5. The first run of a missing step starts at once on the default model.
6. Redoing the transcript lists the transcription engines, ElevenLabs Scribe included, and makes a new set.

## What already exists and is reused

- `AppStore.rerun(_:video:provider:model:engine:)` runs one stage again with a model (people, scenes, exchanges, transcript). Until now only the AI details sheet called it.
- `ModelPicker` is the provider and model picker; `TranscriptionEngineRules.options` lists the engines a file can use.
- `AnalysisStepPresentation.chips` already decides done, missing, outdated and running for people, transcript, speakers, scenes and exchanges.
- `FightActionDetailSheet` is the fight statistics window and already carries Highlight and Pause on impact (same stored switches as the inspector's).
- `TranscriptSheet` edits a transcript; `PersonDetailPopover` shows a person.

## Design

### Rules (pure, tested)

- `Services/FileStepSummary.swift`: the checklist. `rows(_:)` returns one row per step the file's type expects (people, scenes, fight action, transcript, speakers, exchanges), then the transcript when the type does not expect one, then fight research for fight footage. A row has a state (done, missing, outdated, running, optional), a one-line result and how it is redone (a model of an AI task, a transcription engine, no choice). `headline(_:)` gives "5 of 5 steps done" or "2 of 4 done · 1 outdated · 1 missing"; optional rows are not counted.
- `Services/FileStepModels.swift`: the model picked per file and step. Stored on this Mac in user defaults, per profile, keyed by the file's content hash so a rename or move keeps it. Not synced: a shared setting would need a column on a synced table and a server migration.

### Store

- `App/AppStore+StepRedo.swift`: `redoStep(_:video:tag:engine:)` routes a row to the existing work: `rerun` for people, scenes, exchanges and transcript; `scoreFightAction` for fight action; `nameSpeakers` for speakers (no model, it runs on this Mac); `refreshFightResearch` for research.
- `scoreFightAction` and `refreshFightResearch` gain optional provider and model parameters (the analyzer and the research service already accept them or get a provider parameter).

### Views

- `Views/Sources/FileAnalysisSection.swift`: the checklist. Row: state mark, step name, result, the step's own control (Edit… for the transcript, View and Fight Story… for research, Stop while transcribing), then the redo button. A missing step shows Run instead and starts at once. The header carries the headline and Redo All…, which opens the existing analysis plan sheet.
- `Views/Sources/StepRedoPopover.swift`: what the redo replaces, the model picker (or the engine list), the model the last run used, Cancel and Redo. It opens on the file's saved choice, or the task's current model.
- `Views/Sources/FileDetailsSheet.swift`: tabs Overview (file facts, the same checklist, the models and dates behind each step), Fight (the fight statistics window, fight footage only), Fight Research (the research form, fight footage only; explicit Save Changes, and leaving with unsaved edits asks first), Transcript (read-only lines with search, Edit… opens the editor) and People (a card per person with time on screen).
- `Views/AnalyzeView.swift`, `VideoPreviewPane`: the player, the name, Type and Language (still one row each: the pane can be 240 points wide), location and project chips, the checklist, the active batch, the fight graph and counts (the counts still open the frames behind them), Gaze, then File Details… (Command-I) pinned at the bottom. Fight Story… sits in the fight section's header. The Transcript block, the People header, the Fight Action buttons and the Fight Research block are replaced by checklist rows. People stay clickable as small avatars in their row.
- `FightActionDetailSheet` gains an embedded form without its own title row and Done button, and a Mark Strikes button.

## Phases

1. Rules and tests: `FileStepSummary`, `FileStepModels`.
2. Store: `redoStep`, model parameters for fight scoring and fight research.
3. Checklist and redo popover in the inspector.
4. File Details sheet.

## Not in this plan

- The file's saved model is used by redo only. "Analyze N files" and the first run of a missing step use the task default.
- The saved choice is per Mac. Teammates do not see it.
- No Scenes or Exchanges tab in File Details.
- Technique analysis and Gaze keep their own controls.
