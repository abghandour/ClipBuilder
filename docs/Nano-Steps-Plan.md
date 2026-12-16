# Nano in four steps

2026-12-15. Status: implemented, not yet driven in the app.
Mockups: `build-debug/review/express-redesign/claude/neo4/screenshots/` (generator `neo4/gen.py`).

## Name

The tab formerly called Neo is **Nano**. The code rename is done (types, files and labels:
`NanoModel`, `AppStore+Nano`, `Views/Nano/`, `WizardMode.nano`, "Open in Nano").
Stored names keep "neo" so nothing already saved is lost: `WizardMode.nano`'s raw value
`"neo"`, the `neo.<profile>.*` defaults, the `neo_reels` table, the `neo:` selection tag,
the `"neo"` overlay-fill form key and the pane-width keys.

## Idea

Nano is a four-step flow, with a step bar in the toolbar: **Video › Recipe › Transcript › Preview**.
Each finished step shows what was chosen, and a click on it goes back to that step.
The recipe sets everything about the look. In Nano the user changes only the words kept and the title.

## Which videos

Nano only takes **interviews, podcasts and talking heads** (`VideoType.interview`, `.podcast`,
`.talkingHead`). Step 1 lists only those. A line under the grid counts the project's other
videos ("3 other videos (2 fights, 1 training) are made in Express or Full") with a link to
Express. A video with no type yet is listed with a Set Type control, and joins the list once
its type is one of the three. Step 2 offers only recipes for these types; fight recipes are
not shown. The fight-moments path in today's Neo goes away.

## Steps

| Step | Shows | What the user does |
| --- | --- | --- |
| 1 Video | Cards for the project's interviews, podcasts and talking heads: type, length, transcript state (reviewed, not reviewed, transcribing, none with a Transcribe button) | Pick one |
| 2 Recipe | Recipes for the three types, each drawn with a frame from this video, those for the video's own type first; an inspector lists what the picked recipe sets | Pick one. To change a look, use Edit Recipe in Recipes… |
| 3 Transcript | The transcript with the AI's passages already chosen to fit the recipe (Talking Head: the whole clip without the small talk), the reel's passages, a length meter against the recipe's target, each language's review state | Accept, drag to add words, remove a passage, Suggest Again, fix a word |
| 4 Preview | A preview with the recipe applied, an editable AI title, the recipe's languages, a read-only summary of the recipe | Edit the title, then Generate (split button for languages). Open in Builder covers anything else |

After rendering, the same screen shows the finished reels with a switch between languages,
the Instagram caption, Post, "Another from This Video" (back to step 3) and "New Video" (back
to step 1).

## Voices before a dub (point 3)

When the picked recipe dubs, Continue on step 2 first checks every person who speaks in the
video (the speaker map's people) for a voice for each dub language. If anyone has none, a
sheet opens: **Voices for the Spanish dub** (mockup `02b-voices`). One row per person:
avatar, name, the voice in use or "No voice yet" with how long they speak alone in this
video, and a voice menu (their clones, the profile's voices, a stock voice). When a person
speaks long enough alone, the row offers **Clone from This Video…**, which opens the existing
voice clone picker on this video. Continue stays disabled until every person has a voice;
the choice is saved on the person, so the sheet does not come back for them.
Generate checks again (the people may have changed) and opens the same sheet. Voices are
chosen per person, never per line. Express and Full get the same check before a dubbing
Generate.

## Transcript review (points 4 and 5)

Reviews are per file and per language, made where the transcript is edited (the transcript
sheet's Review menu, from Sources). The wizards never mark anything reviewed. Nano's step 3
only shows each language's state, and links to the transcript sheet when one is not
reviewed. The step 3 mockup's Mark English Reviewed button goes; it becomes Review
Transcript…, opening the sheet.

Before any AI Wizard tab (Nano, Express, Full) starts a Generate that dubs, it checks the
reviews: the spoken language when the reel shows captions or dubs from it, and every dub
language's translation. If one is not reviewed, an alert opens before anything renders
(mockup `04b-review-prompt`):

- **Review [Language] Transcript** (default): opens that file's transcript sheet on that language; nothing is generated.
- **Skip [Language]**: generates without that language's version (shown only when other languages remain).
- **Generate Anyway**: goes ahead as the AI wrote it.

No alert when every needed language is reviewed. A run with several files names up to five
of them, grouped by language. This replaces the alert's "don't ask again" setting for dubbing
runs: a dub always asks while a language is unreviewed.

## What leaves Nano

The Look panel (caption, music and logo pickers, the Dub toggle, overlay rows, "Changed from
the recipe" with Revert, Save Look as Recipe, Fill with AI), the Recording column, per-clip
move up/down, and fight moments.

## Open decisions

1. A video with no type yet: list it in step 1 with Set Type (planned), or hide it?
2. Skip [Language] when it is the only dub: hide it (planned), or offer "Generate Without the Dub"?
3. Keyboard: ⌘↩ continues or generates, ⌘[ goes back.

## Implementation notes

Built 2026-12-15 with the planned defaults: an untyped video is listed in step 1 with Set Type
(Continue waits for a type); Skip [Language] is hidden when it is the only dub; ⌘↩ continues on
steps 1–3 and generates on step 4, ⌘[ goes back. Debug build-for-testing passes; no tests run,
nothing driven in the app.

Where things live:

- Rules (pure, tested): `Services/Nano/NanoSteps.swift` (`NanoStep`, `NanoVideoFilter`,
  `NanoRecipeFilter`, `NanoRecipeSummary`, `NanoPassagePick`), `Services/Dubbing/DubVoiceCheck.swift`,
  and the dubbing prompt in `Services/UnreviewedTranscriptNotice.swift` (`dubPrompt`, `skipping`,
  `targets`). Tests: `NanoStepsTests`, `DubVoiceCheckTests`, `DubReviewPromptTests`.
- Store: step actions, Suggest Again and Generate at the end of `App/AppStore+Nano.swift`; the voice
  check and the dubbing branch of `generateCheckingTranscripts` in `App/AppStore+GenerateReview.swift`.
- Views: `Views/Nano/NanoWizardView.swift` (container, footer, `NanoStepBar` shown in the AI Wizard
  tab row by `WizardHostView`), `NanoVideoStep`, `NanoRecipeStep`, `NanoReelColumn.swift` (step 3:
  `NanoTranscriptStep`, passage panel, `NanoReviewChips`), `NanoPreviewStep` (step 4 and the finished
  view), `Views/DubVoicesSheet.swift`. `NanoLookPanel`, `NanoRecordingColumn` and `NanoRecipeSheet`
  are gone.

Differences from the plan and mockups:

- AI passages come from the existing Soundbites task (`findSoundbites`, run as a `.soundbites`
  AppJob) and are fitted to the recipe's `targetDurationSeconds` (default 30 s, up to 1.25×) in
  spoken order. "Opens on a question" is not attempted. The AI picks only for a reel never saved;
  Suggest Again replaces the passages as one Undo step. Another from This Video asks again and
  prefers passages not in the reel just made. Talking Head (video type, or a Talking head recipe)
  keeps the whole-clip seed.
- Step 2 lists recipes whose kind is Interview, Podcast or Talking head, own kind first, plus a last
  "Not sorted by type" section for recipes with no kind (they are not fight recipes, and hiding them
  could leave the step empty). A recipe is picked with one click; the inspector replaces the mockup's
  "Last used" badge with the usual in-use tick.
- The step bar sits at the right end of the tab row (PageTabs' accessory), not right after the tabs.
  It also holds the "N reels" menu of reels made here.
- Step 4's preview is the existing still (`NanoStill`) with a passage picker and a slider, not a
  playing preview; Watch Rough Cut shows it moving. A video with no analyzed scene (a Talking Head is
  transcribed only) has no still and says so.
- The finished view's Instagram caption is read-only (Write Caption, Copy Caption, Rewrite); there is
  no caption-save API to edit it in place. The thumbs rating and Builder button stay.
- Voices: a person's dub voice is the profile's existing `dubVoices[personKey]` (one voice for every
  language). ElevenLabs voices are checked in every dub language; a Mac or Siri voice speaks one
  language, so only the first dub language is checked for those engines and the dub keeps picking a
  stock voice for the rest, as before. A language whose voice list cannot be read holds nobody.
  Clone from This Video… shows for ElevenLabs only, when the person speaks 30 s or more alone in the
  video. The sheet covers all dub languages at once ("Voices for the Spanish and French dubs").
- Review prompt: one alert per language, the spoken language first; Skip is offered only for a dub
  language (skipping the original would not keep its words out of the dubs). After a Skip the next
  unreviewed language asks again. The dubbing alert has a Cancel button besides the three in the
  mockup. Sources' Make Talking Head keeps the old warning (with "Don't warn") and no voice check.
- Fight moments and Fill with AI are gone from Nano; the `"neo"` overlay-fill form key is no longer
  used by any view but is kept as a stored name.
