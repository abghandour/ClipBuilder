# Nano: Open In Builder, Express or Full

2026-12-15. Status: implemented, not yet driven in the app.

## Idea

Nano step 4's "Open in Builder" button becomes a split button styled like the
Generate split (`SplitActionButton`). The main part still reads "Open in Builder"
(`hammer`) and does what it did. The menu lists:

- **Builder**: the reel as a Builder timeline (unchanged).
- **AI Wizard · Express**: the same reel set up in Express.
- **AI Wizard · Full**: the same reel set up in the Full wizard.

After opening, the user can change anything that wizard offers. Nothing in Nano
changes.

## What each target gets

| Nano | Express | Full |
| --- | --- | --- |
| Video | Express's source (`videoPath`), Footage kind Transcript | The source: the recording for a podcast recipe, the video's Analyze batch otherwise |
| Recipe and the look | Nano's look fields (the recipe laid over the profile defaults, as Nano holds them) through `WizardPresetBridge.miniSettings`; the recipe becomes Express's recipe in use | The recipe through Full's own path (`writeRecipeSettings` over the wizard's defaults) plus the reel's own fields (overlay words, headline switch); the recipe becomes Full's recipe in use |
| Passages (step 3) | The video's Express transcript picks, replaced, one pick per passage, same order and ranges | A saved, kept selection (mini_batch NULL) whose Take 1 is Nano's plan: one clip per passage, same order and ranges |
| Title | The fixed overlay's first text when the recipe's overlay has words to fill. Express has no headline card, so a title typed without such an overlay is not carried; a one-line notice says so | The selection's name and the plan's headline |
| Languages | The recipe's dub fields (including "Project's languages") and lip sync, resolved by Express at Generate as Nano does | The recipe's dub fields, resolved by Full at Generate |

The mapping is pure, in `Services/Nano/NanoOpenIn.swift` (`nonisolated enum NanoOpenIn`), with
`NanoOpenInTests`.

## Asking first

Express and Full own their settings as view state, so the target tab decides,
after it opens, whether loading would overwrite work of its own. It asks with a
confirmationDialog ("Replace the current Express setup?" / "Replace the current
AI Wizard setup?") when:

- its settings have hand changes from the recipe in use (the same rule as Load
  Recipe in that wizard's Settings: `RecipeShelfModel.handChanges`, now shared
  with `RecipeShelf`); or
- (Express) the video already has transcript picks other than Nano's passages,
  or other items (Q&A, Highlights, fight picks) in its reel.

Cancel goes back to Nano and loads nothing. Replace loads. Without such work it
loads at once.

## Not carried, or carried with a caveat

- Express: Q&A, Highlights and fight picks already kept for the video stay in its
  reel (the dialog says so); Nano's passages join after them.
- Express: a title typed in Nano without a fixed overlay with words (it lives on
  the headline card, which Express does not draw).
- Full: a video with no Analyze batch and no scenes cannot be a Full source; the
  selection is still saved, the Footage list shows every selection, and a notice
  says so.
- Full: other kept selections of the same video stay kept and render with it.

## Rules followed

No long work in a sheet (the writes are short DB transactions run from the
store). The control is visible (the split button). Labels are one line and
fixed size. No new Codable stored properties.
