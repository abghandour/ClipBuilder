# Recipe editor: change a recipe where you see it

December 21, 2026; built December 22, 2026. Status: implemented, uncommitted, not released. Questions answered by the user: any overlay can be moved by dragging or by a spot (top, middle, bottom; left, center, right); a caption drag with two speakers moves both, Option-drag moves one.

**Today:** Edit Recipe can only mark each setting Set, Ask or Leave out. To change a value or move an overlay, you load the recipe in a wizard, change it there, then save it over the old one.

**Goal:** open a recipe, drag things on the picture, change any setting beside it, and save.

## Phase 1: change every setting
- Edit… opens a large editor: preview on the left; Picture, Audio, Overlays and Package tabs on the right.
- Each row gets its real control (length, caption style, overlay design and timing, framing, music, dubs), reusing Express's controls where they exist.
- Set / Ask / Leave out stays, as a small menu on each row.
- Name, kinds and description move to a Details tab.
- Only the settings you touch are written, so anything the editor can't show stays as it was.

## Phase 2: move things on the picture
- The preview keeps its steps through the reel, so elements don't pile up on one still.
- Every overlay can be moved: captions, name tags, each overlay text or image, the headline card and the logo.
- Two ways to move one: drag it for an exact spot, or pick a spot from its position menu (top, middle or bottom; left, center or right). Drag an overlay's edges to resize it. Snapping works as in the rough cut window.
- The headline card and logo get a position setting for the first time, so rendering changes for them too; recipes without it look as they do today.
- With two speakers, dragging a caption moves both speakers' captions; Option-drag moves only that speaker's.
- Clicking an element opens its settings. Reset Position puts it back.
- Dragging a name tag changes the recipe, never the person's own saved tag position.
- The drag handles and drawing already exist in the rough cut window; they need to work on recipe steps.

## Phase 3: open it from where you work
- Nano steps 2 and 4: Edit Recipe… opens the editor on the current video, then returns you to the same step.
- Express and AI Wizard: the same button beside the recipe.

## Saving
- Save makes the next version, for the whole team when the profile is shared. Save as New Recipe leaves the original alone.
- Undo and redo work until you save; closing with changes asks first.
- If a teammate changed the recipe while you were editing, the app asks before replacing their version.
- Finished reels don't change.

## Checks
- Tests: untouched settings survive, a drag saves the right position, version and conflict rules.
- In the app: move an overlay, save, make a Nano reel, and compare the reel with the preview.

## As built (differences from the plan)
- December 29, 2026 (user request): the separate "Name and Kinds…" sheet is gone. The editor has a Details tab beside Picture, Audio, Overlays and Package: name, kinds, description, and "What the recipe sets" with Set / Ask / Leave out per setting and an Edit link to the tab that changes it. One draft (`RecipeDraft`) holds everything, so one undo and one Save cover all tabs. A tab with unsaved changes has a dot; rows the recipe leaves out or asks for are badged; the header shows the next version when the save makes one (a new name, kinds or description alone does not). Length and End card moved into Package.
- If a teammate saved meanwhile, the app asks only when both changed the settings, or the same detail differently; otherwise the two are merged.
- The preview is one still showing every element, with a Moment stepper through the video's moments, not the recipe's steps.
- Clicking an element does not open its settings yet; each element has a row under Positions with a Move To spot menu and Reset.
- Express makes no headline card, so the headline settings matter only for Nano and the AI Wizard.
- December 22, 2026 (user request): the headline card moved into the Overlays tab and became a design like the others. "Headline design" picks Built-in (the old drawn card, still the default) or any saved overlay design; the design's first replaceable text gets the headline, the second the brand name, with Starts at / Duration and a position. New options `headlineOverlayTemplate`, `headlineStart`, `headlineDuration`; the render lays a designed headline as a final overlay block (`WizardFixedOverlay.headlineBlock`) instead of the per-clip brand layer.
- Code: `Services/Recipes/RecipeEditorEdits.swift` (pure rules, tested in `RecipeEditorEditsTests`), `Services/Recipes/RecipeDraft.swift` (the draft, tested in `RecipeDraftTests`), `Views/Recipes/RecipeEditorSheet.swift`, `Views/Recipes/RecipeDetailFields.swift` (kinds and choice list, shared with Save as Recipe), `App/AppStore+RecipeEditor.swift`. New options `headlinePosition`, `watermarkPosition`, `nameTagPlacement` (custom positions only).
