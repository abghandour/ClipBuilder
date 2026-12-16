# Recipe preview as steps through the reel

Date: December 15, 2026. Status: phases 1-3 implemented, not yet driven in
the app (phase 4, the live check, is open). Requested by the user on
December 15, 2026: "this preview is garbage. ideally we would display multiple
stills of the recipe where the user can see the differences during the video
without having it all at once. the stills can be seen by going next and
previous."

## What is wrong today

- **Everything at once.** Each recipe still draws every element the recipe
  adds on top of each other: the fixed title, the caption, the name tag and
  the logo. The result is unreadable, e.g. "Every strong moment" over
  "Porque eu não queria sentir isso" over "VIRNA".
- **Busiest moment.** `WizardPreviewComposite` (`drawBlock`) samples each
  overlay block at its busiest moment
  (`WizardPreviewComposite.busiestMoment`), the time when the most of its
  items show. Captions and the name tag are drawn at the footage moment
  whatever the reel time.
- **The strip.** The three roles in `RecipeMoments.roles` (hook, words,
  signature) are three places in the footage, not three points in the
  reel. Each is just as stacked.

## The user's answers (December 15, 2026)

- **Where:** the Recipes detail (Resources › Recipes), Nano steps 2 and 4,
  the Edit Recipe sheet's Snapshots, and the Express and Full recipe
  shelves.
- **Stills:** one per change: a still each time something appears or
  disappears.
- **Kind of still:** a fast composite (the quick preview compositor, made
  time-aware), not exact renders.
- **Thumbnails:** the small row becomes the step strip. Clicking a step
  jumps to it, and Previous/Next move one step. Another Moment picks a
  different part of the footage.

## Design

### Steps: a pure planner

`nonisolated enum RecipePreviewSteps` in `Services/Recipes/` (new), with
tests.

- **Input:**
  - the recipe's resolved `WizardOptions` (`RecipeOptions.options`)
  - the reel length (the recipe's target length, else 30 s)
  - the profile's templates and styles
- **Output:** an ordered list of `Step { time, label, shows: Set<Element> }`.
- **Elements**, with their reel-time windows taken from the same settings
  the renderer uses:
  - the fixed overlay / title, per item of its design: start, end, and
    staggered items
  - the headline
  - the name tag (its start and duration)
  - captions (from the first spoken word, with a gap where the title asks
    captions to wait)
  - B-roll (where the plan puts the first cut-away, estimated from the
    recipe's B-roll density)
  - drawn pauses and impact freeze, when on
  - the logo / watermark (whole reel)
  - the end card / signature (its last seconds)
- **Steps.** A step starts at every boundary where the set of visible
  elements changes. Each step's time sits a little inside its window, so
  fades are over.
  - Steps shorter than 0.4 s are merged into their neighbour.
  - At most 7 steps: the shortest middle ones are dropped first, and the
    first and last steps are always kept.
- **Labels** name what is new at the step, written as "0:00 Title",
  "0:03 Name tag", "0:08 Captions", "0:12 B-roll", "0:41 End card". A step
  where something leaves says "0:05 Title off".

### Drawing a step: a time-aware composite

- **Explicit time.** `WizardPreviewComposite.Input` gets an explicit reel
  time and a `stepMode` flag.
- **Step mode.** Overlay blocks are drawn at that time; `busiestMoment` is
  not used. Captions, the name tag and the end card are drawn only when
  their window contains the time.
- **Callers outside step mode keep today's behaviour,** including the
  rough-cut preview and the drag layout, which relies on sampling the
  busiest moment.
- **Footage frame.** The base frame is the chosen footage moment plus the
  step's reel time, clamped to the scene. A B-roll step uses a cached
  B-roll still from the profile's library when there is one. Otherwise it
  dims the frame and labels it "B-roll cuts in here".
- **Cache.** Each step image is cached in the snapshot cache. The key adds
  the step's time and element set to today's key. The current step renders
  first, then its neighbours, then the rest, all off the main actor.

### The control: `RecipeStepPreview`

`Views/Recipes/` (new), one view used everywhere:

- **Big still.** The step image, with the step label and "2 of 5" as plain
  secondary text under it, not a chip.
- **Previous and Next.** Chevron buttons beside the still, using
  `.buttonStyle(.borderlessHover)`. The Left and Right arrow keys work when
  the preview has focus. At the ends, the buttons are disabled rather than
  wrapping.
- **Step strip.** Small thumbnails of every step in order, with the current
  one outlined. A click jumps to that step.
- **Another Moment.** Picks a different footage moment and keeps the
  current step index.
- **Footage.** Recipes detail, the Edit Recipe sheet and the shelves use the
  recipe's moment footage, as today. Nano steps 2 and 4 use the chosen
  video. Step 4 shows the typed title and the chosen passage's time.

### Where it replaces what

- **Recipes detail:** the big still plus the Hook / Words / Signature row
  become `RecipeStepPreview`.
- **Edit Recipe sheet:** the Snapshots area becomes `RecipeStepPreview`. It
  refreshes as Set / Leave out choices change.
- **Nano step 2:** the inspector preview. **Nano step 4:** `NanoPreviewStill`.
- **Express and Full shelves:** the recipe's preview in the shelf's detail.
- **Recipe cards (not asked).** Cards in galleries keep one poster, but the
  poster becomes the first step, which no longer stacks. Say so in the
  implementation notes. If the user wants cards to step too, that is a
  follow-up.

### Saved moments

- `VideoRecipe.moments` (roles hook, words, signature) stays readable.
- The first moment is the footage anchor; the others are ignored by the
  step preview.
- New recipes save one anchor moment. No migration is needed.

## Phases

1. **Planner.** `RecipePreviewSteps` with tests:
   - a title-only recipe gives "Title" then "Title off"
   - a name tag and staggered title items give separate steps
   - short steps are merged
   - the 7-step cap keeps the first and last steps
   - an end card gives the last step
   - B-roll off gives no B-roll step
2. **Composite step mode** and the step-keyed cache. Test that a step image
   draws only the elements its window says. Compare with `compareDecoded`
   or a pixel check against single-element composites, not byte equality.
3. **`RecipeStepPreview`** and the swap at each place listed above.
4. **Live check** in a scratch instance on the recipe from the screenshot
   ("Solo Story · B-Roll" and the YouTube trailer recipe). Step through
   every still and confirm no two elements overlap that don't overlap in a
   real render (one real render of the same recipe for comparison).

## Open decisions

- **B-roll stills.** A B-roll step uses a real library still when one is
  cached; otherwise a dimmed frame with a label. Should it instead always
  show the label, so it never pretends to know which B-roll the AI will
  pick?
- **Card posters.** Cards show the first step. Would a different step be
  better, such as the first step with captions on?

## Implementation notes

December 15, 2026, phases 1-3. Debug build-for-testing passes; the new tests
have not been run (they run in `scripts/release.sh`).

### Where things are

- Planner: `Services/Recipes/RecipePreviewSteps.swift`, tests in
  `ClipBuilderTests/Services/Recipes/RecipePreviewStepsTests.swift`.
- Composite step mode: `WizardPreviewComposite.Input.step`
  (`StepDraw`: reel time, reel length, elements, headline words, B-roll
  still). `step == nil` is the old still, so the rough cut preview and the
  drag layout keep `busiestMoment`. Tests at the end of
  `WizardPreviewCompositeTests.swift` compare step images with
  single-element composites pixel by pixel.
- Cache: `RecipeSnapshotRequest.step/options/range`,
  `RecipeSnapshotPlanner.stepRequests` (recipe on an anchor moment, or a
  cut reel's passages), `RecipeSnapshotPlanner.plannedSteps` (off the main
  actor), and `RecipeSnapshotCache.request(_:store:urgent:)`, which moves a
  step preview's renders, current step first, to the front of the queue.
  `PreviewKey.step` keeps step renders apart in the model's LRU.
- Control: `Views/Recipes/RecipeStepPreview.swift`, used in the Recipes
  detail, the Edit Recipe sheet's Snapshots, the Load Recipe sheet's detail
  column (Express and Full shelves), Nano step 2's inspector and Nano step 4.

### Timing taken from the render

- Fixed overlay: `WizardFixedOverlay.block` over the reel length, expanded
  with `expandingOverlayBlocks`, one element per item, so staggered items
  are their own steps.
- Watermark: the whole reel (logo or `watermarkBlock`).
- Headline: the whole reel when `includeHeadline` (the render burns it on
  every clip).
- Name tag: the first clip, as `WizardNameTags` spans the clip it labels.
  The clip length is the pacing's first interval when the cadence is set,
  else the whole reel; in Nano step 4, the first passage.
- B-roll: `WizardOptions.requestsBRollBreaks`, cutting in at
  `PodcastHighlightBRollPlanner.leadIn` for `longestCut` (VIP focus:
  `VIPBRollSchedule.lead` / `maximum`). Those two numbers were literals in
  the planner and are now named constants there.
- Pause on contact: `WizardStrikePauses.requested`, held for
  `strikeImpactFreeze`.
- End card: `WizardEngine.makesOutroCard` and `outroCardSeconds` (2.5 s),
  both pulled out of `prepareAssembly`, after the reel, drawn on its own
  with `BrandRenderer.outroCard`.

### Deviations

- **Captions waiting for the title.** No render rule makes captions wait
  for a title ("Move each phrase" moves them, it does not delay them), so
  captions run from the first spoken word, which the planner takes as 0 s
  (the reel opens on speech). A title and captions at 0:00 share a step,
  as they share the frame in the render.
- **B-roll density.** There is no density setting; the step is the first
  cutaway at the planner's own lead-in and length.
- **Pause placement.** A strike's place depends on the footage, so the
  pause step sits at the middle of the reel and is labelled on the still
  ("Pause on contact"); the still cannot show the freeze itself.
- **Headline words.** The headline comes from the AI plan at render time;
  the Recipes and shelf previews draw "Your headline here". Nano step 4
  draws the typed title (`nanoHeadline`).
- **B-roll still.** The profile's B-roll scene (`isBRoll`, a favourite
  first, then the best scored) in the open project, through the thumbnail
  cache; else the dimmed frame with "B-roll cuts in here". Which still
  shows is not in the cache key, so a newly tagged B-roll scene shows on
  the next edit of the recipe.
- **Not stepped:** intro and outro videos (bumpers), the compilation
  intro card, and a name tag returning on later clips.
- **Nano step 4.** The steps walk the reel's passages in order, so the
  passage buttons and the scrub slider are gone; the step strip replaces
  them. Another Moment is hidden there (the footage is the reel's own).
  `NanoStill.swift` is no longer used and was left in place.
- **Recipes cards.** Each card shows one poster, the first step, instead of
  the Hook / Words / Signature row. Every `RecipePoster` (Load Recipe tiles,
  Nano tiles, the Compare pair) now draws the first step by default
  (`firstStep: false` restores the old busiest-moment still). A recipe
  modelled on a published reel still shows that reel's frame on its card.
- **Saved moments.** Keep These Moments became Keep This Moment and, like a
  newly saved recipe, saves one anchor moment.
- **Speakers.** A step shows only whoever is talking, as the
  reel does; the old posters drew a caption for every speaker.

## Review fixes (December 15, 2026, nano-th review5)

- **Headline and end card.** A recipe preview reads `includeHeadline` and
  `includeOutro` as off unless the recipe sets them
  (`RecipePreviewSteps.recipeOptions`): Express never makes either, Nano
  only when the recipe says so. Nano step 4 shows no headline when the
  Title is empty.
- **B-roll.** Only automatic cutaways (`addsAutomaticBRoll`: no manual
  B-roll, a format that takes B-roll, the switch on, VIP focus or
  instructions). While B-roll shows, the logo, headline, name tag and
  captions are hidden (burned into the clip under it); the fixed overlay and
  a template watermark stay.
- **Pause.** Only when the render keeps it (`makesPause`: not dubbed, no
  middle bumper, no automatic cutaways), labelled "Pause on contact".
  Drawn pauses alone get no step: they follow drawings on the footage.
- **End card.** The fixed overlay and a template watermark are laid over
  the reel plus its end card, as the render does, so they show on it.
- **Step time.** A merged or capped step is drawn inside the stretch where
  its own elements show, not the widened one.
- **Cache.** Step keys add the drawn footage time, the scene's bounds and
  the templates' content; the profile stamp adds the brand name, the
  Instagram handle and the default pacing; Nano step 4 adds transcript and
  people versions. A step preview owns its renders: a newer plan or closing
  it drops the superseded ones (`RecipeSnapshotCache.release(owner:)`).
- **Nano step 4** builds its reel off the main actor, 200 ms after the last edit.
