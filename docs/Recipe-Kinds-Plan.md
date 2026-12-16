# Several video types per recipe

Date: December 15, 2026. Status: implemented, not yet driven in the app (December 15,
2026). Requested by the user on December 15, 2026: "make it
so the user can choose more than one type of video per recipe".

## Today

- `VideoRecipe.kind` (`Services/Recipes/VideoRecipe.swift`) is one free-text
  string: "Fight", "Interview", "Talking head", and so on.
- The Edit Recipe sheet (`Views/Recipes/RecipeSaveSheet.swift`) has a Kind
  text field plus a "Kinds" menu that replaces the text.
- `VideoRecipes.kind(for: VideoType)` maps a video type to its kind.
  `VideoRecipes.forVideo` puts recipes of that kind first ("For this
  video"). Nano step 2, the recipe shelf, and the default Talking Head
  recipe lookups all read the single kind.

## Change

- **Model.** `VideoRecipe` gets `kinds: [String]? = nil`, which is Optional,
  so old JSON decodes.
  - `kind` stays as the list's first entry, so older builds and teammates on
    older builds still see one kind.
  - The effective list is `kinds ?? [kind]`: cleaned, de-duplicated without
    regard to case, with empty entries dropped.
  - Recipes live in the profile document (`video_recipes`), so Team Sync
    carries the new key with no server change.
- **Rules.** Every place that compares a recipe's kind switches to the
  effective list. A recipe matches a video when any of its kinds matches.
  - `VideoRecipes.forVideo`.
  - Nano's step 2 sections: a recipe with two kinds shows under each of them.
  - The "Talking head" recipe lookups (`talkingHeadRecipe`, the default
    Talking Head recipe in Express).
  - The Recipes view kind filter (`RecipesView` builds its list from every
    kind of every recipe).
  - The kind chip on recipe cards and the shelf, which shows "Interview ·
    Podcast".
  - `RecipeMigration` and `RecipeStarters` keep writing one kind.
- **Control.** In the Edit Recipe sheet, the Kind text field and "Kinds"
  menu become one row:
  - The chosen kinds as removable tokens, plain text with an ×, in the
    sheet's existing style.
  - A "Kinds" menu with a checkmark per known kind (the video types plus
    every kind already used in the profile), toggling each one.
  - An "Other…" field for free text, which adds a token.
  - An empty list is allowed: the recipe is "Not sorted by type".
- **Save.** Writes `kinds` (or nil when there is only one) and `kind =
  kinds.first`.

## Picking shows only recipes for the video's type

User rule, December 15, 2026: "when picking a recipe you should only see
recipes for the same type of video."

- **Where the rule applies.** It applies wherever a recipe is picked for a
  run:
  - Nano step 2
  - the Express recipe shelf
  - the Full wizard recipe shelf and Load menu
  - the Generate menu's recipe choices

  The video's type comes from `VideoRecipes.forVideo` and the shared-type
  rule: the type every run video shares.
- **Matching recipes only.** The list holds recipes with a kind matching
  that type, and nothing else. There is no "Other recipes" section, no
  "Not sorted by type" section in Nano, and no unrelated recipes below the
  matching ones.
- **No type.** When the videos have no type, or the run mixes types, nothing
  is filtered. A line says "Set the video type to see only its recipes",
  with the type control next to it, since a hidden filter would read as
  missing recipes.
- **No matching recipe.** The list shows:
  - "No recipes for <Type> videos yet"
  - "New Recipe for <Type>", which opens Recipes with the kind preset
  - the starter for that type when one exists, as Nano step 2 already does
    for Talking Head
- **Recipes page.** Resources › Recipes, where recipes are managed rather
  than picked, keeps showing every recipe, with its kind filter.
- **A recipe that no longer matches.** If the remembered or applied recipe
  doesn't match, for example after the video's type changed, it is not
  re-applied silently. The panel falls back to the newest matching recipe,
  or to none.

## Tests

- Old JSON with `kind` only decodes, and its effective list is `[kind]`.
- `forVideo` matches on any kind, regardless of case.
- Duplicates and blank entries are dropped.
- Saving keeps `kind == kinds.first`.
- A two-kind recipe appears in both Nano sections (`NanoSteps` grouping).
- The picker list for a typed video holds only matching recipes. With no
  type, or mixed types, it holds all of them. With no match, it is empty.

## Verify

Build, then in a scratch instance:
- Give a recipe the kinds Interview and Talking head.
- Check it shows first for both video types in Nano step 2 and in Express.
- Check the card reads "Interview · Talking head".

## Implementation notes

December 15, 2026. Debug build-for-testing passes; the new tests
(`RecipeKindsTests` and the updated `NanoStepsTests`) have not run.

- **Model.** `VideoRecipe.kinds`, `kindList`, `matches(kind:)`,
  `setKinds(_:)` and `kindsLabel`. `VideoRecipes.picking(_:type:)` and
  `pickable(_:type:)` hold the picking rule. Team Sync carries `kinds`
  inside `video_recipes` with no server change. An older build that saves
  a recipe drops `kinds` (it decodes and re-encodes without it).
- **Nano step 2.** One section, for the video's type. With the picking
  rule, the test "a two-kind recipe appears in both Nano sections" became
  "it is offered for each of its types". A video with no type, which Nano
  step 1 does not allow, lists every recipe under the type line.
- **Generate menu.** No Generate menu lists recipes (its split button
  picks languages), so there was nothing to filter there. The rule covers
  Nano step 2 and the Load Recipe sheet, which Express and Full share.
- **No match.** `RecipeNoMatchView` offers New Recipe for <Type> and the
  first starter of that type the profile lacks
  (`RecipeStarters.names(for:)`). New Recipe opens Resources › Recipes
  through `AppStore.requestedNewRecipeKind`, with a new-recipe sheet
  started from the AI Wizard's current settings and the kind preset.
- **No type or mixed types.** `RecipeTypeFilterNotice` holds the line
  and the control: the video's type picker for one video, a Set Type menu
  that types every video for several.
- **A recipe that no longer matches.** The Load sheet starts on the
  recipe in use only while it matches, else on the newest that does. The
  shelf header says "Not for <Type> videos" beside it. Express and Nano
  replace a non-matching recipe with the newest Talking head recipe on a
  Talking Head video, as they already did when no recipe was in use. The
  Talking Head pick seed ignores a recipe in use that is not for the
  type. Nano's step 2 already required an offered recipe and falls back
  to the newest matching one. Settings already applied in Express or Full
  are never rewritten.
- **Edit Recipe sheet.** The kinds show as tokens with an × button,
  next to a Kinds menu with a checkmark per kind and an Other… field
  (Return adds it).

