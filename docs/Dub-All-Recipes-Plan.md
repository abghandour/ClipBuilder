# Every recipe dubs and lip-syncs into the profile's languages

Date: December 15, 2026. Status: implemented, not yet driven in the app (Debug build-for-testing passes; `RecipeDubAllTests` not run).
Requested by the user on December 15, 2026: "update all recipes (standards and
existing) to support dubbing (with lipsync turned on) using eleven labs …
for dubbing and the best sync labs model for lip sync. it should also
generate the videos for all languages the profiles support. … no need to dub
and lip sync when the language matches the native language of the video."

## Decisions (the user's answers, December 15, 2026)

- **Voice model:** ElevenLabs Eleven v4 (`eleven_v4`). There is no ElevenLabs
  "sync3"; Sync 3 (`sync-3`) is Sync Labs' best lip-sync model and is the one
  used for lip sync.
- **Where the models are set:** app-wide settings, not recipe fields.
  - The ElevenLabs model becomes `eleven_v4`.
  - The lip-sync model becomes `sync-3`.
  - The dub engine becomes ElevenLabs.
- **Cost:** on in every recipe, starters included, with no extra confirm.
  - Lip sync with Sync 3 is about $0.133 per second of output per language.
  - A 45 s reel in 3 languages is about $18 per Generate, plus ElevenLabs
    credits.
- **Languages:** every recipe follows the project's languages
  (`dubLanguagesFrom = "project"`, docs/Dub-Project-Languages-Plan.md): the
  project's dub list, else the profile's list. The video's own spoken
  language is never dubbed or lip-synced.

## Changes

1. **Starters.** Every `RecipeStarters` recipe sets:
   - `dub: true`
   - `dubLanguagesFrom: "project"`
   - `lipSync: true`

   It keeps a `dubLanguage` / `dubLanguages` snapshot of the profile list,
   for older builds.
2. **Existing recipes: a one-time migration per profile.**
   - Every recipe in the profile's `videoRecipes` gets the same three
     settings, set (not asked, not left out). Its version goes up and its
     `updatedAt` is set, so Team Sync carries the change.
   - It runs once per profile, recorded in the profile document.
   - It is idempotent: a recipe that already has the three settings is left
     untouched.
   - Recipes deleted or added later are not revisited. A recipe a user later
     turns Dub off in stays off.
3. **App settings.** These are set once, on first launch of this build:
   - ElevenLabs model `eleven_v4`, if this ElevenLabs account offers it; the
     settings view already checks `showsElevenLabsV4`. Otherwise it stays on
     the current model and the log says why.
   - Lip-sync model `sync-3`.
   - The profile's dub engine: ElevenLabs.

   All of them stay changeable in Settings afterwards.
4. **Run rules.** These are already in place; verify and pin them with tests:
   - The spoken language is dropped from the run's dub languages
     (`LanguageTarget.runDubLanguages`).
   - The original-language version is neither dubbed nor lip-synced. Lip sync
     runs only on dubbed language versions.
   - With no dub language left (the project and profile only list the video's
     own language), the run makes the original only, as today.
5. **Voices and cost.** These are already in place:
   - The voice check asks for an ElevenLabs voice for every speaker, for
     every language.
   - The ElevenLabs usage estimate and the lip-sync cost line show before
     spending, where they do today.

## Captions follow the spoken language (user rule, December 15, 2026)

"The captions should always match the video's spoken language." Every
version's captions are in the language heard in it: the original in the
video's spoken language (from its transcript), each dub in its dub language.
Captions are never translated for the original.

- `WizardOptions.effectiveCaptionLanguage` is the dub language or nil;
  `previewCaptionLanguage` (previews show the original) is always nil.
- The Express "Caption language" (Native / English) picker and the Full
  wizard's Caption language picker are gone. With Dub on, both show
  "Captions are in the language spoken in each version."
- A rough cut plays the source audio with no dub, so it captions in the
  spoken language even for a run that dubs.
- Stored values stay decodable and are inert: `MiniWizardSettings.englishCaptions`,
  the `wizard.captionLanguage` default, `WizardOptions.captionLanguage` and a
  recipe's `captionLanguage` never change captions. Recipes no longer list,
  compare or save `captionLanguage` (`RecipeFields.retiredKeys`); the Express
  preset bridge neither writes nor reads it; the AI assistant no longer offers
  it and tells the model captions follow the spoken language.

## Not changed

- The voice-review and transcript-review prompts before a dub.
- Recipes in other profiles: each profile migrates when it is opened.

## Tests

- **Migration:** the three settings are set, the version goes up, a second
  run changes nothing, and asked or left-out dub fields become Set.
- **Starters:** every starter has the three settings.
- **Spoken language:** a run whose spoken language is in the dub list skips
  that language, for both dub and lip sync.

## Implementation notes

December 15, 2026.

- **Pure rules.** `Services/Recipes/RecipeDubAll.swift`: `RecipeDubAll`
  (`isApplied`, `applying`, `migrated`) and `DubDefaults` (the Eleven v4
  choice). "Set" means every dub key (`RecipeDiff.dubSourceKeys`) and
  `lipSync` are in the settings and none is in `asks`. The pass writes
  `dub`, `dubLanguage`, `miniDubLanguage`, `dubLanguages`,
  `dubLanguagesFrom = "project"` and `lipSync`. A recipe that already
  names languages keeps them as the snapshot; otherwise the profile's
  list (`AppStore.profileRecipeDubSnapshot`), else the app default.
  `dubLanguage` is never blank: a blank one reads as Dub off in
  `RecipeOptions.optionShaped`.
- **Starters.** `RecipeStarters.recipe(named:dubSnapshot:)` applies the
  same rule after the baseline, so every starter is already migrated at
  version 1. Add Starter passes the profile's list. "Dubbed to English"
  keeps en-US as its snapshot but now follows the project too, as the
  plan says for every starter.
- **Where the pass runs.** `AppStore.ensureRecipeDubs()`
  (`App/AppStore+RecipeDubs.swift`), from a root `.task` in `ContentView`
  keyed on the profile name and `teamSync.syncing`, and at the end of
  `ensureVideoRecipes()` (recipes migrated from presets or taken from the
  team). It needs the recipes loaded (`videoRecipes != nil`) and
  `videoRecipesReady`. A team profile also waits for no sync and no open
  join or adoption (`Database.recipeDubsState()`), and takes the flag from
  the team's document when another Mac already ran the pass. The pass is
  a few dictionary edits, run on the main actor after the one await,
  re-checking `profileGeneration` and the profile name. It also sets the
  profile's dub engine to ElevenLabs (skipped on a team profile that has
  no editing defaults yet), saves once, and forgets the changed recipes'
  cached snapshots.
- **Team Sync.** `BrandProfile.recipeDubsVersion` is coded
  `recipe_dubs_version`, added to `TeamProfileDocument.keys`, so it rides
  the profile document's `document_json`. No Supabase column and no schema
  bump. Merges keep the higher value, as `starters_version` does
  (`TeamProfileDocument.risingVersionKeys`).
- **App defaults.** `AppStore.applyDubDefaultsAtLaunch()`, once per Mac
  (`AIConfig.dubDefaultsVersion`, coded `dub_defaults_version`): lip
  sync `sync-3`; ElevenLabs `eleven_v4` unless there is no key, or the
  account's model list is known and lacks it (as `showsElevenLabsV4`
  reads it). The keychain and model list are read off the main actor;
  skipped on the test host. The log line says which model and why.
- **Lip sync on the original.** Checked: `LanguageTarget.options(_:for:)`
  clears `lipSync` on the original's copy, and `WizardEngine` lip-syncs
  only with `options.lipSync == true` and a dub on the document. A
  project list holding only the spoken language resolves to the
  original alone with `lipSync` cleared (`resolvingProjectDubs`). No
  change was needed. Tests pin it.
- **Side effects of dubbing everywhere.** A run with any dub cuts every
  language like a dub (`runIncludesDub`): no pause on contact and no
  filler cuts, on the original too, whenever the project or profile has a
  dub language. Recipe previews no longer show the "Pause on contact"
  step (`makesPause` reads `dubbedRun`). Starters migrated in a profile
  move to version 2 and lose the Built-in badge (`BuiltInItems` keys on
  version 1); newly added starters keep it.


## Review fixes (December 15, 2026, nano-th review8)

- **Team profiles never migrate from a stale copy.** The pass runs on a
  team profile only after this Mac pulled the team's document in a
  completed sync this session (`TeamSyncState.pulledProfileID`), with no
  join or adoption open, and only on recipes whose version equals the
  team's copy as last pulled (`Database.recipeDubsState().teamRecipeVersions`,
  read from `sync_wire_rows`, not this Mac's waiting document). Recipes
  edited here and not uploaded, or not in the team's copy, are left as
  they are. It asks for one more sync right after, so the change is
  uploaded at once.
- **The pass's flag is never uploaded away.** `saveSyncProfile` opens an
  adoption when the profile lacks `recipe_dubs_version` and the synced
  document has it (a Mac that synced it on an older build), like the other
  1.1xx keys. `ensureVideoRecipes` takes it with the team's recipes.
  `TeamProfileDocument.applying` and every merge keep the higher of the
  rising versions (`starters_version`, `recipe_dubs_version`), from either side.
- **A teammate's profile is no longer dropped on pull.** (Superseded by the Profile sync rule below.) Before, a pull of
  `profile_documents` while this Mac had its own change waiting skipped
  the teammate's row and pushed this Mac's whole document over it (any
  profile edit, not only this pass). Now the two are merged against the
  server's copy as last seen (`TeamProfileDocument.mergedDocument`): the
  teammate's fields win except the ones changed here, and the merged
  document is pushed. In a recipe both sides edited, the teammate's wins
  when it is at a later version.
- **Dub engine.** A team profile waits until it holds the team's editing
  defaults (`RecipeDubAll.teamPassMayRun`); with none on the team it seeds
  them with ElevenLabs, never Mac voices.
- **Spoken language from every source.** `ProjectLanguageResolver.spokenLanguage`
  reads the user's choice, the transcript's or detection's language, then
  the active transcript's (`transcriptFacts`), then the project's one
  spoken language. `runSpokenLanguages` uses it, so a transcribed video is
  not dubbed or lip-synced into its own language. `WizardEngine.renderSelection`
  also drops a dub into the language of the reel's sources' transcripts
  (`LanguageTarget.droppingSpoken`) and logs it. Fixed lists rely on that
  engine guard; the picker still shows what the recipe names. Nano's
  Languages chips leave it out too.
- **App defaults.** Lip sync is set at once, with no wait. The ElevenLabs
  model has its own stamp (`AIConfig.elevenLabsDefaultsVersion`): set only
  when the account answered (models listed, or a key without the models
  permission). No key, offline, a server error, a rejected key or a
  keychain error leaves it unstamped, so it is checked again on the next
  launch and when a key is saved in Settings. One check at a time
  (`applyingDubDefaults`). A model picked in Settings during the check stays.
- **Make Talking Head** checks voices and always asks for transcript reviews
  before a dub, like the wizards; a skipped language is not made.
- **Muted source.** A recipe with `muteSource` (Fighter Hype) keeps Dub off,
  in the starters and the migration: it has no speech to dub, and every
  dub failed with no translated speech. The engine also drops dubs from a
  run that mutes its source.
- **Where it runs.** `ContentView` runs `ensureVideoRecipes` (which ends in
  the pass) for every profile, whatever page is open; an imported profile
  runs it again; Nano's recipes load again after a sync.
- **Save first.** The pass saves the migrated profile before it becomes the
  open one; a failed save leaves it to run again.
- Make Talking Head's fallback starter carries the profile's dub list; Nano's
  still preview waits while a new Talking Head draft is being seeded.

### Profile sync rule (December 15, 2026, the user's decision after review10)

The field-by-field merge of the shared profile document (review8 and
review9 above: `TeamProfileDocument.mergedDocument`, `merge`, `adding`,
`mergeNamedList`, `Database.mergedProfileDocument`) is removed. Four review
rounds kept finding lost or resurrected fields in it. The rule now:

- **No mixing.** The profile is one document. This Mac's copy and a
  teammate's are never combined field by field, on a pull or in the
  adoption after a sync (`TeamProfileDocument.adopting`).
- **A waiting change is uploaded only onto the copy it was made from.**
  The copy last seen is the server's row in `sync_wire_rows`. It is
  recorded on every pull and on every acknowledged upload. A pull of
  `profile_documents` while this Mac's change waits in the outbox:
  - The server still holds the copy last seen: the pulled row is not
    applied, the baseline stays, and the change is pushed.
  - A teammate's newer document, or no copy recorded: their document is
    taken whole, the waiting change is dropped (no upload), and the user
    gets a "Profile change replaced" notice and status line, so they can
    redo it. If the two documents are the same, nothing is said.
- **Adoption after a sync:**
  - No edit here since the cycle began: the synced document.
  - Edits here and the document unchanged: this Mac's profile, queued for
    the next upload.
  - Both changed: the synced document, with the same notice.
- **Older builds.** Keys a profile from before them lacks (`laterKeys`:
  editing, presets, recipes, starter set, recipe dub pass, team folder) are
  taken from the document, not read as edits. The upgrade adoptions in
  `saveSyncProfile` now measure against the synced document, not the
  edited profile, so edits made before the first sync survive (review10
  new bug #3). A document from a build without recipes still keeps this
  Mac's recipes and the higher starter set.
- **The recipe dub pass is no longer a rising key.** A team document
  without `recipe_dubs_version` is taken as it is: its recipes have not
  had the pass, which then runs on them after the sync.
- **A join takes the team's document as it is** (`joining`, set by the
  join's pull). This Mac's recipes, starter set and dub pass are never
  stamped onto the team's unmigrated recipes or presets (review10 new
  bug #4). `ensureVideoRecipes` then migrates the team's presets if the
  team has no recipes. `ensureRecipeDubs` runs the pass on the team's
  recipes after the first completed sync.
- **Released builds (1.177) are unchanged on the wire.** The same
  document, columns and schema gate are used, and they keep unknown keys
  such as `recipe_dubs_version`. They still upload a waiting change over a
  teammate's: this build takes their result whole on the next pull. If a
  1.177 Mac pulled a teammate's document, skipped it (recording it as the
  copy it saw) and was stopped before its push, its first sync on this
  build cannot tell that its waiting change predates that document. The
  change is uploaded, as 1.177 would have done.
- Tests: `ProfileDocumentMergeTests` (two Macs through `SyncEngine`); the
  merge tests in `SyncMappingTests`, `VideoRecipeTests`,
  `RecipeDubAllTests` and `SyncEngineTests` now pin the whole-document
  rule.

### Review 9 fixes (December 15, 2026, nano-th review9)

- **The profile merge's baseline follows every upload.** (Kept; the merge itself is superseded by the Profile sync rule above, as are the next three items.) Acknowledging a
  pushed `profile_documents` row now records it in `sync_wire_rows`, as for
  the field-merged tables. Before, an upload whose pull was stopped left the
  older copy as the baseline: the next merge read the uploaded fields as
  fresh edits here (over a teammate's later edit) and lost a revert here to
  the upload's echo. A pulled document that is not applied (unreadable)
  leaves the baseline as it was.
- **No baseline:** a waiting change met with no recorded copy merges against
  an empty one: every key both have is the teammate's, and what only this
  Mac has joins it. Before, this Mac's whole document went over theirs.
- **A key both sides added is the teammate's.** `TeamProfileDocument.merge`:
  when the copy last seen lacks a key and the teammate's document has it,
  theirs is kept and only the sub-keys theirs lacks are added from here
  (`TeamProfileDocument.adding`). Editing defaults seeded on a first save
  no longer replace a teammate's new ones. The team folder and dub language
  pairs follow the same rule as a pair, and a key cleared here is left out,
  never written as an explicit null (which the profile's own encoding
  omits, so the next save re-queued a change).
- **A pull that adds nothing uploads nothing.** When the merge equals the
  teammate's document the waiting change is dropped, so no identical upload
  makes every Mac pull it again.
- Tests: `ProfileDocumentMergeTests` (document merge and two Macs through
  the engine: a teammate's added key, different fields, one field, a revert
  after a stopped pull, an acknowledged upload as baseline, a no-op pull, a
  cleared team folder).
- **Teams without recipes yet.** On a team whose document has no recipes
  (synced before 1.173) the pass now covers every recipe the migration gave
  this Mac; before it skipped them all and still marked the pass done for
  the team. The team-version adoption saves before it changes the open
  profile. `ensureVideoRecipes` runs the pass inside its loop, so a call
  made while the pass waits runs both again.
- **One source of truth for the spoken language.** `spokenLanguage`: the
  user's choice, then the active transcript set's language, then the
  video's own (detection, or a stamp from a set that may no longer be
  active), then the project's one language. The render's guard reads the
  same through `Database.runSpokenLanguages` (video records plus
  `activeTranscriptLanguages`, the query `transcriptFacts` uses, and the
  project's resolved languages), so it neither drops a dub the run
  checked nor dubs a video into the language the user set. A reel with a
  clip in another or an unknown language leaves nothing out. `videos.language`
  is not rewritten on a set switch: the active set is read first.
- **Fixed lists and muted source before the run.** `LanguageTarget.runDubLanguages`
  and both `resolvingProjectDubs` leave the spoken language out of a fixed
  list too, and a run that mutes its source has no dubs. Voice checks,
  transcript-review prompts, the split Generate menu and Nano's chips ask
  only for what renders. The Full wizard's `generateDubLanguages` does the
  same. Review Dub skips a language that has nothing to dub and fails only
  when none has.
- **ElevenLabs default.** A model picked in Settings stamps the one-time
  default, so Eleven v4 never replaces it later. Saving a key while a check
  waits queues a new check with the models Settings just read (no second
  request); the older check's answer is dropped. A 403 "permission" answer
  counts as a key without the models permission.

### Review 10 fixes (December 15, 2026, nano-th review10, languages part)

The Team Sync profile merge findings of review10 (section 1 #1 and #4, new
bugs #1 to #4) are handled separately.

- **A hidden mute never drops Express dubs.** `MiniWizardSettings.resolvingProjectDubs`
  takes the mute the run applies (`mutesSource(for: flow)`: the toggle on
  and shown, fight and training only), not the remembered toggle that
  `effective(for:)` clears on talk. Every Express call site passes the flow
  (`AppStore.resolvingProjectDubs(_:flow:)`).
- **Muted areas do not make a reel look mixed.** `WizardEngine.renderSelection`
  reads the spoken language from the selection's heard clips only, not the
  muted other areas of a layout block, so a one-language reel still drops a
  dub into its own language.
- **The original's language tag.** `nativeLanguageCode` reads each video's
  language as the guard does (`Database.runSpokenLanguages`: the user's
  choice first), so the original is tagged, and post text translated, in
  the language the run left out.
- **Full wizard: a saved selection's own videos.** `presentationOptions(for:)`
  leaves out the selection's videos' spoken language, not the page's
  sources'. `formOptions` passes the mute it sets to
  `generateDubLanguages(spoken:mutesSource:)`, so a stale music count no
  longer drops every dub once music is gone.
- **A deleted transcript takes its language stamp.** `deleteTranscriptionSets`
  sets a transcript-stamped `videos.language` to the remaining active set's
  language, or clears it. The user's choice and detection stay.
- **Notices say why.** Express and Nano no longer show "no project dub
  languages" when the source is muted; Express's Review dub caption and
  Nano's Languages line say the source is muted.
- **Nano step 2** shows the resolved spoken language, leaves it out of a
  fixed list and says a muted recipe dubs nothing (`NanoRecipeSummary.languagesValue`).
- **Removing or clearing the ElevenLabs key** drops a check still waiting on
  the old key (`applyDubDefaults(account: .noKey)`), so it cannot stamp the
  Eleven v4 default.
- Not changed: `videos.language` is still not rewritten on a set switch
  (the active set is read first).
- Tests (`RecipeDubAllTests`, not run): a hidden mute keeps Express dubs,
  Nano's Languages row, a deleted set's language stamp.

### Review 11 fixes (December 15, 2026, nano-th review11)

Against the tree after "Captions follow the spoken language".

- **#1 Adoption never mixes through missing or unknown keys.**
  `TeamProfileDocument.adopting` reads a later key this profile lacks as
  "not an edit here" only when the copy last seen has it, and fills it
  from the document only when the document still equals that copy. Whether
  the document moved on compares every key, including the later builds'
  keys and keys this build does not know. A teammate who set the team
  folder, a first preset or new editing defaults, or a newer build's key,
  while this Mac edited the profile, now gets their document taken whole
  with the notice.
- **#2 The notice belongs to its profile.** The status line and notice are
  shown only if the cycle's generation and profile are still current after
  reading the flag, and the flag is cleared only once shown. The notice
  names the cycle's profile and adds to the status ("3 changes waiting ·
  profile change replaced") instead of replacing it.
- **#3 The adoption's notice is durable.** `completeSyncProfileAdoption(_:replacedLocalEdits:)`
  sets the `replaced` flag in the same transaction; the in-memory flag is
  gone. A Stop or failure later in the cycle reports it on the way out
  (the error path calls the report too), or on the next sync.
- **#4** `detachSync` clears `sync_profile_flags`.
- **#5 A join stopped on an older build is still a join.** `syncProfileAdoption`
  reads `joining` as the join flag, or an open bootstrap on a profile that
  never completed an adoption. A `member` flag is set by every completed
  adoption, and by `seedFootageSync` when it reopens a finished bootstrap,
  so a member's reopened pass is not taken for a join (the reviewer's
  plain `|| initialSyncPending()` would have been).
- **#6 Full wizard: heard clips only.** `heardVideos(of:)` reads a plan's
  videos as the render does: the clips' sources, not a layout block's
  muted areas, and unknown (no dub left out) when a video is not in this
  library. `presentationOptions(for:)` and `dubSpokenLanguages` use it;
  `keptTakeVideos` (transcript checks) is unchanged.
- **#7** Disk snapshot keys carry `RecipeSnapshotKey.renderRevision` (2), so
  posters and step stills an earlier build cached with dub captions are
  drawn again. Step stills on Nano are memory-only already.
- **#8** A document without recipes keeps this Mac's recipes together with
  their `recipe_dubs_version`, so the pass does not run again over recipes
  the user turned Dub off on.
- **#9 Nano step 2 grid:** the raw width is compared before snapping: the
  grid shrinks as soon as it no longer fits and grows only once 16 pt more
  is free.
- **#10** `OverlayAvoidancePreview` (its only caller is the preview column)
  measures the captions the preview draws (`previewCaptionLanguage`), not
  a dub's.
- **#11** Express's Review dub caption says the video is already spoken in
  the fixed list's language instead of "no project dub languages"; Nano's
  tile line leaves out the dub for a muted recipe.
- **#12** Removing or clearing the ElevenLabs key drops a waiting check
  before any suspension.
- Tests: `ProfileDocumentMergeTests` (team folder, editing defaults and a
  newer build's key meeting an edit during the sync; an edit on an
  unchanged document; a notice after a cycle stopped past the adoption;
  detach clears the flags; a join stopped on an older build; a reopened
  bootstrap on a member; an older build's document and the dub pass).

### Review 12 fixes (December 15, 2026, nano-th review12)

Against the tree after "Review 11 fixes".

- **#1 A reopened member bootstrap pulls the profile as usual.** The join
  branch of `applySyncRows` (drop the waiting change, set `joined`) runs
  only when the `member` flag is off. A member whose bootstrap
  `seedFootageSync` reopened keeps the ordinary rule: its waiting change is
  pushed if the server still holds the copy last seen, otherwise the
  teammate's document is taken whole with the notice. An older build's
  document without recipes no longer wipes this member's recipes, since the
  adoption is not a join. This also finishes review11 #5.
- **#2** `saveSyncProfile` treats an open bootstrap as an interrupted join
  only without the `member` flag. A member's edit made before the reopened
  pass syncs is saved and uploaded, not reverted to the synced copy.
- **#3 The notice follows the adoption.** A pull that drops the waiting
  change sets `pulled_over`, not `replaced`. `completeSyncProfileAdoption`
  turns it into `replaced` in the adoption's transaction, and
  `profileReplacedNoticePending` is false while an adoption is open. A
  cycle that fails or stops between the pull and the adoption says nothing.
  The next adoption takes the teammate's document and tells the user.
- **#4** `MultitrackRenderer.captionLanguage(_:)`: a dubbed timeline
  captions in `dub.language`. A stored `captionLanguage` is never read.
- **#5 VIP focus counts only B-roll that is really set.**
  `requestsBRollBreaks(manualCuts:)` is true for B-roll instructions, or for
  manual cutaways on the clip, with the switch on. `manualBRoll` no longer
  counts by itself, because Express and Nano set it on every run to keep
  the full wizard's planner out. The render (`WizardPodcastTimeline`, the
  clip's `brollCuts`) and the Express preview (`WizardPreviewFraming`,
  `manualCuts` from the clip's reviewed cuts) give the same answer. Nano
  adds no B-roll at all: `NanoSettings.options` and Nano's step stills
  (`RecipeSnapshotCache.plannedSteps(manualBRoll:)`) turn `useBRoll` off.
- **#6 Full wizard: no VIP cutaways without instructions.**
  `WizardEngine` calls `WizardPodcastBRoll.adding` only when
  `requestsBRollBreaks` is true, and `adding` checks the same.
  `RecipePreviewSteps.addsAutomaticBRoll` follows that rule.
  Podcast highlights (`PodcastHighlightBRollPlacement.plan`,
  `PodcastHighlightTimeline.build`, the finder's framing context) pass
  `requestsBRollBreaks` instead of `useBRoll`.
- **#7 `captionLanguage` is never saved.** `VideoRecipes.excludedFields`
  and `WizardPresetStore.presetFields` drop `RecipeFields.retiredKeys`. It
  is gone from `AISettingsPreferences.wizardKeys`,
  `WizardPresetStore.nullableFields` and the starters' baseline.
  `RecipeSaveSheet` saves no retired key. Dropping one is not counted as a
  new version.
- **#8** Express's Review dub caption says the video is already in the
  project's language when the project has dub languages and all of them are
  the spoken one.
- **#9** Ask AI's first example no longer asks for Portuguese captions.
- Tests: `ProfileDocumentMergeTests` covers a reopened member bootstrap
  meeting a teammate's change, an older build's document on a reopened
  member, an edit during a reopened member bootstrap, and a stop between
  the pull and the adoption. `SyncEngineTests.waitingProfileEditGivesWay`
  now expects the notice after the adoption. `DubCaptionTimingTests`
  checks that a stored language never overrides the dub. In
  `FramingPlannerTests`: the B-roll-break rule, Nano keeping the VIP, and
  the VIP camera for manual cuts. `WizardPreviewCompositeTests` checks the
  Express preview with no cutaways. `VideoRecipeTests` checks that the
  retired key is not saved, and `WizardAssistantTests` checks the examples.

### Review 13 fixes (December 15, 2026, nano-th review13)

Against the tree after "Review 12 fixes".

- **#1 Same-language dub takes are cleaned up on each Mac, not for the
  team.** `removeSameLanguageDubTakes` deletes with the sync triggers
  suspended and drops any waiting upload of the deleted rows, so no
  tombstone goes out. Timelines are local, so only the Mac that holds
  them can tell whether a take is still played. Each Mac decides from its
  own references: saved timelines, the Builder's before-run copy, the
  timelines of generated videos (Library reopens them), the open Builder
  document, its autosave, and timeline saves still queued. The in-memory
  ones can only keep a take. A teammate's tombstone that does arrive (from
  a build without this fix) still removes the row in `applySyncRows`. Its
  audio file is unlinked only when no `dub_takes` row left names it and no
  saved document here plays the take (`unusedDubTakeFiles`); before, it
  was unlinked unconditionally. A second Clip Builder instance on the same
  data folder is not coordinated with. It shares the database and the
  autosave file, so its saved and autosaved timelines protect their takes.
  Only an unsaved edit that has not autosaved yet is unprotected.
- **#2** `AppStore.removeSameLanguageTranslations` re-checks the task, the
  profile generation, the profile name, the library and the sync state
  before every write. It never runs while a cycle is running, attaching,
  queued (`TeamSyncState.cycleInFlight`) or held for a profile
  replacement. It re-reads the open document and queued saves right before
  the dub-take pass. It has its own `.task`, keyed on `cycleInFlight`, so
  it runs once the cycle's job has finished, not while it is still
  attaching. A run after a failed sync is harmless: the pass is
  idempotent.
- **#3 Translation deletes stay synced** (the user's decision for this
  data). The rows of `transcripts` and `transcript_reviews` still waiting
  for their shared identity take it before the DELETE
  (`settleSyncIdentities`, the same settling `deleteVoiceProfiles` does,
  now shared). The tombstone then names the row teammates hold. Dub takes
  send no tombstones (#1), so they need none.
- **#4 Podcast highlights keep the VIP on screen.** With VIP focus and no
  B-roll really set (`requestsBRollBreaks`), `PodcastHighlightBRollPlacement.plan`
  returns no cuts, and `PodcastHighlightTimeline.build` neither plans nor
  lays over cuts, including ones handed in. Both use
  `PodcastHighlightBRollPlacement.resolvedFraming`. This finishes review12 #6.
- **#5 Builder dubbing skips lines already spoken in the dub language.**
  `DubTranslationGate.ensure` leaves those lines out and translates only
  the rest. A video whose lines are all in the dub language returns no
  rows without calling Apple Translation or the AI. `DubPreparation.prepare`
  logs it and leaves its own speech playing, so a mixed timeline dubs only
  its other videos. If nothing is left, it says the clips are already
  spoken in that language. `TranscriptTranslator.translateBatched` returns
  early when every line is already in the target language.
- **#6 The schema gate confirms the table.** `SyncSchemaGate.admit` probes
  every table added above the server's version (`tablesAdded`: 19 adds
  `transcript_reviews`) with a read of no rows
  (`SupabaseClient.hasTable`). It runs before binding in `SyncEngine.sync`
  and `TeamSyncState.attach`. A schema-18 server without the table is
  `serverNotReady`. The live server at 18 with the table passes.
- **#7** `VideoRecipes.bumpsVersion(from:to:)` decides the new version for
  both the save sheet's confirmation and its save, ignoring retired keys
  in settings and asks. `VideoRecipes.duplicate` leaves retired keys out.
  This finishes review12 #7.
- **#8** `AnalyzeView.init` removes an absurd stored Sources layout from the
  defaults before the Table reads it. A layout written while the table is
  up is dropped and the table is rebuilt (`.id(columnLayoutToken)`).
- **#9** The dub-take pass matches a legacy set's '' key with
  `NULLIF(g.transcription_key, '')`.
- **#10** The dub-take log line is written only when something was removed.
  It no longer repeats on every launch for kept takes. After translation
  rows are removed, `transcriptCounts` is re-read. Partly fixed: a set's
  `hasTranslations` still counts a same-language leftover until the pass
  runs. The pass waits for the first sync on a team profile.
- Tests:
  - `SyncDubTakeTests`: two Macs and a third, older-build Mac through
    `SyncEngine` (local cleanup, a tombstone sparing used and shared audio).
  - `SameLanguageTranslationCleanupTests`: two Macs through `SyncEngine`, an
    unpushed review deleted under its shared identity.
  - `SameLanguageDubTakeCleanupTests`: no tombstones, a waiting upload
    dropped, a legacy set's key, a generated video's timeline.
  - `SyncSchemaGateTests`: tables to confirm, the probe, and an engine that
    stops before binding.
  - `PodcastHighlightBRollPlannerTests`, `PodcastHighlightTimelineTests`.
  - `DubTranslationGateTests`.
  - `VideoRecipeTests`.
  - `SourcesTableColumnsTests`.

### Review 14 and 15 fixes, and same-language takes without exceptions (December 16, 2026)

- **Same-language dub takes are deleted with no exceptions** (the user's
  decision, December 16). `removeSameLanguageDubTakes` deletes every take
  and speaker override in a video's own spoken language, including takes a
  saved timeline, the open Builder document or a generated video's
  timeline plays; re-rendering such a timeline synthesizes again. It stays
  local to each Mac (no tombstones). A teammate's dub take tombstone
  removes the row, and its audio once no row names it. This replaces the
  keep-if-referenced rules of review13 #1 and review14 #2, #6, #8.
- A teammate's in-place edit of a take (new wording, alignment compared as
  JSON, or a Drive id replaced rather than first filled in) removes the
  old audio so the new one is fetched (review14 #1, review15 #3).
- The cleanup runs only after a cycle that completed (`lastCycleCompleted`),
  and `automaticCycle` is observed (review14 #3, #5).
- Builder dubbing: clips already spoken in the dub language keep their own
  speech under "replace original", by origin key
  (`DubSettings.ownSpeechClips`), in preview and export; a language change
  in the inspector clears the list (review14 #4, review15 #1, #2).
- The translation gate and `translateBatched` judge a set by its first
  original line's language, as the store does (review14 #7).
- Sources table: the stored-layout check runs once at launch; a live table
  is reset and rebuilt at most three times per view (review14 #9, review15 #5).
