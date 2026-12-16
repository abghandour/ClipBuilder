# Dub into the project's languages

Date: December 15, 2026. Status: implemented, not yet driven in the app (phases 0–3, December 15, 2026; phase 4 is the live check). Requested by the user
on December 15, 2026: "how can i create a recipe that always generates videos
in all languages that are supported by the profile".

## Problem

A recipe stores its dub languages as a fixed list (`dub`, `dubLanguage`,
`dubLanguages: ["es", "pt"]`). The list is copied from the wizard when the
recipe is saved and never follows the project or profile afterwards:

- Adding a language to the project does not reach recipes saved before.
- One recipe cannot serve two projects that dub into different languages.
- "Leave out" on Dub language keeps whatever the wizard last had, not the
  project's languages.
- The Edit Recipe sheet (`Views/Recipes/RecipeSaveSheet.swift`) shows values
  read-only; the only way to change the list is to set it in a wizard and
  Save as Recipe over the old one.

The languages a project dubs into already exist:
`ProjectLanguageResolver.resolve(project:profile:).dub`
(`Data/ProjectLanguages.swift`). That is the project's `dub` list, or, when
the project has none, the profile's single `editing.footage.dubLanguage`.
This plan also gives the profile a dub-language list (see Profile dub
languages), so the fallback can be several languages.
`AppStore.projectLanguages` returns it for the active project.

## Goal

A recipe (and a wizard run) can say "dub into the project's languages"
instead of naming languages. Each Generate resolves that to the active
project's dub list at run time. Every tab that uses recipes follows it:
Nano, Express, Full, and the batch Pipeline.

## Design

### Setting

- **Key.** A new wizard and recipe field `dubLanguagesFrom`, with two values:
  - `"project"`: the run's dub languages are the project's.
  - Null or absent: the fixed `dubLanguages` list, as today.

  It is a string rather than a bool so a later `"profile"` value fits (see
  Open decisions).
- **Storage.** Recipe settings are a `[String: JSONSetting]` dictionary, so
  recipes need no schema change. `WizardOptions` (`Data/WizardOptionsSteps.swift`)
  and `MiniWizardSettings` get an Optional
  `dubLanguagesFrom: String? = nil`. Old JSON still decodes because the
  property is Optional.
- **Fallback for older clients.** On save, the resolved list is written to
  `dubLanguages` and `dubLanguage` as today. Older builds and teammates on
  Team Sync ignore the unknown key and dub into that snapshot. Only the new
  key makes the list follow the project.

### Where it resolves

- **Shared resolver.** One pure function in `Services/Wizard/LanguageTarget.swift`:

  ```swift
  static func runDubLanguages(from: String?, fixed: [String],
                              project: ProjectLanguages) -> [String]
  ```

  - `from == "project"` returns `cleaned(project.dub)`, dropping the run's
    spoken language: a video is not dubbed into the language it is in.
  - Anything else returns `fixed`.
- **Call sites.** It is applied where the run's options are built, so every
  tab gets the same list:
  - Full and Pipeline: `WizardExpressExtras.apply` and the Full
    `wizardFields → WizardOptions` path set `dubLanguages` and
    `dubLanguage` (the first entry).
  - Express: the generate options built from `MiniWizardSettings`.
  - Nano: `nanoOptions(_:video:)` in `App/AppStore+Nano.swift`, so
    `nanoDubLanguages`, the voice check and `nanoMake` all read it.
- **Which project.** The languages are read for the project the run
  belongs to, captured with the run's other settings. A project switch
  during a run must not change them; reuse the snapshot pattern
  `transcribe(…languages:)` uses.
- **Nothing to dub into.** If the project and profile resolve to no dub
  language, the run makes the original only. The Generate area says "This
  project has no dub languages" next to a button that opens the project's
  languages. Generate does not fail.

### Controls (every feature needs a visible control)

- **Dub languages picker** (`Views/DubLanguagesPicker.swift`, used by Full,
  Express and the Generate menu):
  - A first item, "Project's languages", with a checkmark when chosen. Under
    it, the current list in secondary text: "Spanish, Portuguese".
  - Picking any single language switches back to a fixed list, starting from
    the project's list.
  - A row for opening the project's languages, so the list can be changed
    from here.
- **Edit Recipe sheet:**
  - The "Dub languages" row reads "Project's languages (Spanish,
    Portuguese)", using `RecipeFields.display`.
  - The sheet gains one small editor for this row only: a two-option
    picker, "Project's languages" or "Fixed: Spanish, Portuguese", so a
    recipe can be switched without a wizard round trip. All other rows stay
    read-only, as today.
- **Nano step 2:**
  - The recipe inspector and the "From the recipe" list on step 4 say
    "Dubs into this project's languages: Spanish, Portuguese".
  - `RecipeDescription` writes it the same way into the recipe's
    description.
- **Recipe cards:** the dub chip shows "Project's languages".

### Voices and transcript checks

- `checkDubVoices` and the dubbing transcript prompt
  (`App/AppStore+GenerateReview.swift`) already take the run's dub languages.
  They receive the resolved list, so each project language is checked for
  voices and reviewed transcripts before Generate.
- `dubVoiceCheckLanguages` keeps its rule for Mac and Siri voices: only the
  first language is checked.

### Recipe comparison and Update Recipe

- `RecipeDiff` compares `dubLanguagesFrom` as its own row, "Dub languages
  from".
- While it is `"project"`, the fixed `dubLanguages` list is not compared:
  it is a snapshot, so a different project's list does not show as a change.
- Revert restores both keys together. Extend `WizardPresetBridge.staleLists`
  and `RecipeDiff.reverting`.
- `RecipeOptions.optionShaped` clears `dubLanguagesFrom` along with the dub
  fields when Dub is off.

### Profile dub languages

- `FootageDefaults` (`Data/FootageDefaults.swift`) gets
  `dubLanguages: [String]? = nil`, coded `dub_languages`. It uses
  `decodeIfPresent`, so old profile JSON still decodes.
- `dubLanguage` stays the list's first entry. Older builds and every
  current reader of the single value keep working; writing the list also
  writes `dubLanguage`.
- **Team Sync.** The profile syncs as a document whose `editing` field is
  JSON (`TeamProfileDocument`), so the new key travels inside it. No server
  column and no schema version bump are needed; confirm this during
  implementation before relying on it.
- **Resolver.** `ProjectLanguageResolver.resolve` uses the profile list
  when the project has no `dub` list: `dubLanguages`, else `[dubLanguage]`.
  `LanguageTarget.defaultDubLanguages` and the Pipeline's profile fallback
  follow it.
- **Control.** Where the profile's dub language is set today (Profile
  settings, footage defaults), a multi-select of dub languages replaces the
  single picker, built like the project languages editor. Its caption
  says: "Projects without their own dub languages, and recipes set to
  Project's languages, dub into these."

## Phases

0. **Profile list.** `FootageDefaults.dubLanguages`, the resolver
   fallback, and the Profile settings control. Tests: old JSON decodes,
   the list takes precedence over the single value, and the resolver
   falls back from the project to the profile list.
1. **Model and resolver.**
   - `dubLanguagesFrom` on `WizardOptions` and `MiniWizardSettings`.
   - Preset bridge read and write, and the `staleLists` / diff and revert
     rules.
   - `LanguageTarget.runDubLanguages`.
   - Tests:
     - resolver: project list, spoken language dropped, empty result
     - bridge round trip
     - diff ignores the snapshot list
     - revert restores both keys
     - old recipe JSON without the key
2. **Run paths.** Resolve in Full, Pipeline, Express and Nano. Capture the
   project languages with the run, and show the no-languages notice.
3. **Controls.**
   - "Project's languages" in `DubLanguagesPicker`.
   - The Dub languages editor row in `RecipeSaveSheet`.
   - Wording in Nano's inspector and step 4, `RecipeDescription` and the
     recipe cards.
4. **Verify live** on scratch data:
   - Two projects with different dub lists use one recipe, and each makes
     its own language versions.
   - Adding a language to the project reaches the next Generate without
     touching the recipe.
   - The voice sheet asks for the new language's voices.
   - An older recipe still dubs into its fixed list.

## Open decisions

- **Caption languages.** Recipes hold one caption choice (`captionLanguage`:
  English or the spoken language). The same "project's languages" option
  could caption each language version in its own language, or add every
  project caption language as translated captions. Left out of this plan
  unless wanted.
- **Ask each run.** A recipe could instead ask for the languages at each
  Generate ("Ask" in the sheet). This plan does not add that; "Project's
  languages" covers the stated need with no prompt.

## Implementation notes

December 15, 2026. Phases 0–3 built; Debug build-for-testing passes; the
new tests (`DubProjectLanguagesTests`) have not run.

- **Team Sync.** Confirmed: `profile_documents` has one `document_json`
  column and `TeamProfileDocument` carries `editing` (so
  `footage.dub_languages`) and `video_recipes` as JSON. No server column
  and no schema bump. `SyncMapping.portableJSON` only drops keys ending in
  `path`/`paths`.
- **Spoken language.** `runDubLanguages` takes an extra `spoken:` list.
  `LanguageTarget.runSpokenLanguages` gives it: the language chosen for
  the run's one video, else the project's when it has exactly one, else
  nothing (several videos with different languages drop nothing).
- **Where it resolves.** Full: `dubLanguagesList` reads the project list
  live, and `formOptions` writes the resolved list when Generate starts.
  Pipeline: `wizardOptionsFromForm(projectLanguages:spoken:)` with the
  languages captured at pipeline start. Express: `generateMiniReel`
  resolves at its start, and the Generate panel uses the same for the
  split button and the checks. Nano: `nanoOptions(_:video:languages:)`,
  and `NanoReelRequest.projectLanguages` keeps the languages of a queued
  Generate. Each language's copy (`LanguageTarget.options(_:for:)`) clears
  `dubLanguagesFrom`, so a copy never resolves twice.
- **No languages.** Express turns Dub off for the run; Full and Nano make
  the original only. `NoProjectDubLanguagesNotice` shows in the Dub
  picker and in each Generate area. Its button opens the project's
  languages, or Settings › Profile on the home project.
- **Profile control.** The profile's dub language had no control before.
  The new list is a "Dub languages" section in Settings › Profile, after
  Brand Kit (`ProfileDubLanguagesSection`), not a replacement for an
  existing picker.
- **Diff.** `RecipeDiff.dubSourceCompared` compares the source only while
  both sides dub. A recipe that names languages without the key counts as
  a fixed list. While either side follows the project, `dubLanguage`,
  `dubLanguages` and `miniDubLanguage` are left out too, not only the
  list. `WizardPresetBridge.overlaying` writes `.null` for the source when
  a preset names languages without it, so the Full wizard clears its
  stored "project".
- **Edit Recipe sheet.** The editor is a menu on the dub row ("Project's
  languages" / "Fixed: …"). The "Dub languages from" key has no row of
  its own; it is set, asked or left out with the dub row. Switching to
  Project's languages keeps the stored list as the snapshot; it does not
  write the current project's list.
- **Picker.** The "Project's languages" item shows the list as a second
  line in the menu item. Turning it off, or ticking a language, starts a
  fixed list from the project's.


## Review fixes (December 15, 2026, nano-th review4)

- A resolved run names its languages (`dubLanguagesFrom` cleared on the
  resolved copy), so a Generate held by a voice or review prompt makes what
  was checked; Nano, Full and Make Talking Head capture the languages when
  Generate is pressed. Make Talking Head resolves for the chosen project.
- Update Recipe switching the source writes the list, language and Express
  copies from the live settings and drops the key for a fixed list. Loading
  a Project's languages recipe counts a hand-set language; Compare ignores
  snapshots. The Edit Recipe sheet's dub keys are one row
  (`RecipeSaveRules`).
- Team Sync merges the profile's `dub_language` and `dub_languages` as one
  choice.
