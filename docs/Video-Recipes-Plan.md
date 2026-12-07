# Video Recipes Plan

2026-12-05 · Status: phases 0–4 implemented 2026-12-05 (uncommitted); phase 5 not started. Mockups in `docs/video-recipes/`.

## The idea in one line

A recipe is judged by how the reel looks, so the wizard shows the reel, not the
settings: every saved set of settings becomes a **recipe** shown as posters
rendered on the profile's own footage, with a sentence that says what it makes.
Pick one, answer the one or two things it asks, Generate.

## Job and audience

- **Who:** the editor or operator of a brand profile (Peace Grappler: fight
  breakdowns, interviews, training clips), running Express many times a week
  and the Full wizard when a reel needs more care. Teammates share the profile.
- **Today:** Save Settings / Load Settings sheets in both wizards, a list of
  names with one line of text ("date · recipe · length · critique · captions ·
  music · look"). Nobody can tell two presets apart without loading them, and
  after loading, nothing says what was changed since.
- **Success:** a new reel in three decisions (recipe, footage, the asks); a
  teammate picks the right look without asking; a change to a recipe is a
  deliberate act, never an accident.

## What we have to build on (verified 2026-12-05)

- Presets exist and sync: `MiniWizardPreset` (`Services/Wizard/MiniWizardPresetStore.swift`)
  and `WizardPreset` (`WizardPresetStore.swift`), stored on `BrandProfile`
  (`expressPresets`, `wizardPresets`), merged by name in `TeamProfileDocument`
  (`express_presets`, `wizard_presets`). List rules in `NamedPresets`.
- Express and Full translate through `WizardPresetBridge`.
- `WizardPreviewComposite` renders one still "using the same rasterizers,
  canvas and placement rules as export" from a `WizardOptions` and a frame:
  framing, split-screen cells, captions, speaker order. That is the snapshot
  renderer; nothing new has to draw a caption.
- Caption, name-tag, text-overlay and Look swatches already render through the
  real renderers (`CaptionPreviewImage`, `TagPreviewImage`,
  `TextOverlayPreviewImage`, `LookSamples`).

## Selected direction

Mode: Operate. Inside the existing graphite workbench (DESIGN.md), no new
visual world: footage carries the colour, chrome stays quiet.

1. **The recipe shelf** (mockup 1) replaces the Save/Load buttons at the top of
   the settings column in Express and in the Full wizard. Each recipe is a
   poster at its true output aspect (9:16 tall, 1:1 square), its hook frame
   rendered on this run's footage. One click applies it.
2. **The recipe card** under the shelf: name, version, Team badge, the
   description, and ingredient chips (format, framing, captions, highlights,
   music, length).
3. **Asks each run** (amber): the only controls a recipe leaves open, for
   example the headline (with Suggest) and the length inside the recipe's range.
   "Everything else comes from the recipe."
4. **Changes from the recipe**: every setting that differs from the recipe,
   old struck through and new in bold, each with its own revert, then Revert
   All / Update Recipe / Save as New. "Modified" stops being a word in a title
   and becomes a list you can act on.
5. **All settings** stays, collapsed under the card, with the tabs the wizards
   already have. Settings the recipe sets show a lock; editing one is allowed
   and simply joins the Changes list.
6. **Recipes in Resources** (mockup 2): a Recipes segment beside Captions,
   Text, Looks and Music. Each card shows three moments of the reel (Hook,
   Words, Signature) with their times, two lines of description, chips, asks,
   "Used for N reels". The inspector shows one large snapshot, the moments it
   was rendered on (Another Moment re-rolls them), and every ingredient grouped
   by wizard tab with **Set** or **Ask** beside it. Use in Express / Use in AI
   Wizard. Compare puts two recipes on the same frame.
7. **Save as Recipe** (mockup 3), from a run or from the Changes box: name,
   a description written from the settings (editable), four snapshots from the
   run's kept clips, and "What the recipe sets": tick what the recipe owns, mark
   what it asks each run. Update "Fight Impact" to v4, or Save as New Recipe.

The snapshot's third frame is the recipe's signature, chosen from what the
recipe contains: split screen and name tag for an interview, the impact
freeze for strike highlights, the dubbed caption for a dub, the end card when
there is one.

### Rules this keeps

- The third column (`WizardPlayerColumn`) still plays the kept clips as
  recorded and never renders settings. Snapshots live in the shelf, the
  gallery and the save sheet only.
- No long work in a sheet: snapshots are a few stills, rendered in the
  background and cached; the shelf shows the plain frame until they land.
- Every feature has a visible control (shelf, card buttons, Resources segment).
- Borderless buttons use `.borderlessHover`. Controls-row text is
  `lineLimit(1)` + `fixedSize`.

## Data model

```swift
/// Synced in the profile document as "video_recipes", merged by id.
nonisolated struct VideoRecipe: Codable, Identifiable, Sendable {
    var id: String                       // UUID, stable across renames and Macs
    var name: String
    var kind: String?                    // "Interview", "Fight", "Training", free text
    var version: Int                     // +1 on Update Recipe
    var description: String?             // nil: written from the settings
    var settings: [String: JSONSetting]  // the Full wizard's field shape, as WizardPreset
    var asks: [String]?                  // field keys asked each run
    var moments: [RecipeMoment]?         // where its snapshots were rendered
    var createdAt: Date
    var updatedAt: Date?
}

nonisolated struct RecipeMoment: Codable, Sendable {
    var videoSyncID: String?             // a teammate without the file falls back
    var time: Double
    var role: String                     // "hook", "words", "signature", "end"
}
```

- One canonical shape (the Full wizard's dictionary, already what
  `WizardPreset` stores). Express applies it through
  `WizardPresetBridge.miniSettings(from:)`; fields Express lacks are listed on
  the card as "Full wizard only".
- New stored fields are Optional (synthesized decoding of existing JSON).
- Snapshots are not synced: any Mac renders them again from the settings and
  the moments. Cache key: recipe id, version, moment, source file identity
  (size + modification date via `attributesOfItem`).
- Outputs record `recipeID` and `recipeVersion` in their provenance, which is
  what "Used for N reels" counts.

## Pure pieces (each with tests, under `Services/Recipes/`)

- `RecipeMigration`: Express and Full presets into recipes (Express through
  `WizardPresetBridge.wizardFields`), names kept, duplicates by name merged,
  the old lists left in place for older clients.
- `RecipeDiff`: live settings against the recipe → the Changes rows, with the
  labels the wizard tabs use; ignores `WizardPresetStore.excludedFields`.
- `RecipeDescription`: the sentence from the settings (framing, captions,
  highlights, music, ending), so a recipe is never blank; user text wins.
- `RecipeMoments`: picks the hook, words and signature moments from a run's
  kept clips or from the profile's analyzed scenes of the recipe's kind.
- `RecipeChips`: the ingredient chips in a fixed order.
- `RecipeStarters`: the starter recipes for a content domain (decision 3).

## Phases

0. **Model, migration, sync.** `VideoRecipe`, `video_recipes` in the profile
   and in `TeamProfileDocument` (merge by id), migration from both preset
   lists. No visible change; Save/Load still work. Tests: migration, merge,
   round trip.
1. **Shelf, card, asks, changes** in Express and the Full wizard. Posters are
   the plain source frame for now. Save/Load buttons go; their sheets remain
   reachable from the shelf's "All Recipes…" until phase 3. The Full
   wizard's "Recipe" picker becomes **Reel type**. Starter recipes are seeded
   (decision 3).
2. **Snapshots.** `WizardPreviewComposite` renders hook, words and signature
   per recipe, in the background, cached on disk; "Snapshots on: This run's
   footage / Profile moments".
3. **Recipes in Resources** with the inspector (moments, Set/Ask per
   setting), Compare, Duplicate, Delete (native confirmation).
4. **Save as Recipe** with the written description and the four snapshots;
   provenance on outputs; "Used for N reels".
5. Later, only with real data: each recipe's reels' Instagram reach from the
   insights already fetched.

## Ranges and states

- 0 recipes: the shelf shows one wide tile, "Save these settings as your first
  recipe", and the existing settings below as today.
- Typical 3–8; the shelf scrolls sideways past 6, the gallery filters by kind.
- No footage yet in a run: posters use profile moments; no analyzed footage in
  the profile: the plain caption swatch on graphite.
- A recipe from a teammate whose moment video is missing here: render on the
  nearest local scene of the same kind, say so in the inspector.
- A recipe newer on the team than here (version conflict): last writer wins
  per id, as presets do now; the card shows "Updated by the team".

## Decisions (user, 2026-12-05)

1. The Full wizard's existing "Recipe" picker (`ReelRecipe`, the reel format)
   is renamed **Reel type** in phase 1. Only the label changes: the stored key
   `formatPreset` and the `ReelRecipe` ids stay, so saved runs and presets
   still load. "Recipe" means only the bundle from then on.
2. A recipe carries the AI instructions. `aiInstructions` leaves
   `WizardPresetStore.excludedFields` for recipes (presets keep excluding it),
   is listed under Package as "AI instructions", and can be Set or Ask. The
   diff and the save sheet show it like any other setting.
3. A profile with no recipes and no presets is given starter recipes once,
   as ordinary editable recipes (no special status, deletable). They are
   chosen by the profile's content domain and render on its own footage like
   any other:
   - Fight: Fight Impact, Interview Split, Training Cut.
   - Podcast / interview: Interview Split, Talking Head (speaker focus, word
     captions), Quote Card (1:1, lower-third captions).
   - Other: Talking Head, Quote Card.
   Seeded on the first Mac that opens the profile after phase 0; the team gets
   them through sync, and a `starters_seeded` flag in the profile document
   stops a second Mac seeding again. Starters move from phase 5 to phase 1.

## Mockups

Rendered from HTML with frames from the Peace Grappler footage; caption lines
come from that profile's transcripts (the Portuguese ones are translations of
them). Snapshot times, version numbers and "Used for N reels" are
illustrative. Rebuild with `docs/video-recipes/mockup-source/render.sh`.

- `docs/video-recipes/1-express-shelf.png`: Express with the shelf, card, asks and changes.
- `docs/video-recipes/2-recipes-gallery.png`: Resources › Recipes with the inspector.
- `docs/video-recipes/3-save-as-recipe.png`: Save as Recipe from a run.

## Implementation notes (2026-12-05)

- Code: `Services/Recipes/` (model, migration, starters, fields, diff,
  description and chips, moments, options and snapshot key),
  `App/AppStore+Recipes.swift`, `Views/Recipes/` (shelf, poster, snapshot
  cache, save sheet, gallery). Tests: `VideoRecipeTests`.
- Recipes is its own Resources row (`SidebarSection.recipes`), like every
  other resource, instead of a segment.
- Migrated and starter recipes get ids from their names (`preset-<name>`,
  `starter-<name>`), so two Macs that migrate or seed at once merge into one.
- Seeding waits while a team join is still adopting the shared profile.
- The save sheet shows three snapshots (hook, words, signature), not four.
- Snapshots render one at a time through `WizardPreviewModel` and are cached
  in `~/Library/Caches/ClipBuilder/RecipeSnapshots`; the key includes the
  profile's caption, text-style and logo choices.
- Provenance: `WizardOptions.recipeID` / `recipeVersion`, stamped in
  `generateWizardBatch` and `renderWizardSelection`; "Used for N reels"
  counts `generated_videos.settings_json`.
- The Save/Load preset sheets are gone (`Views/PresetSheets.swift` deleted);
  the preset lists stay on the profile for older clients.
- Fixed on the way: `AISettingsPreferences.wizard` now reads captions and
  headlines back from the text mode that `write` stores, so remembered
  answers no longer switch captions off.
- Review rounds (agy neon, 2026-12-05) shaped the comparison: a wizard
  compares a recipe as it would hold it after applying (Express through
  `WizardPresetBridge`, Full through `AISettingsPreferences.wizardHeld`), so
  values one wizard cannot hold never show as changes; Update Recipe writes
  only the changed rows into the recipe as stored. Menus stored as several
  keys (on-screen text, brand elements, audio) are set, reverted and updated
  together and cannot be asked one key at a time.
- Starters (user, 2026-12-05): every profile gets its domain's starter set
  once per `RecipeStarters.version` (`starters_version` in the profile
  document, highest wins), presets or not; a newer set adds only missing
  starters by id, so deleted starters stay deleted. Fight: Fight Highlights,
  Fight Analysis, Podcast · Rotating Talker, Podcast · Split Screen.
  Podcast/interview: the two podcast starters and Quote Card. Resources ›
  Recipes has an Add Starter menu, grouped by kind, for any starter: also
  Training Cut, Dubbed to English, Fighter Hype, Teaser, Press Conference,
  Clean Interview Cut, Square Feed Post and Landscape YouTube Clip.
