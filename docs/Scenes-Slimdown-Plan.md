# Scenes Slimdown Plan

Date: 2026-12-09. Status: accepted 2026-12-09 with the recommended option for D1–D4; phases 1-5 implemented 2026-12-10, driven live on a scratch copy the same day; Neon review pending. The first four bugs from the critique were fixed in d8cbe07 and are not part of this plan.

## Why

A design critique of the Scenes section (agy Gemini Neon, impeccable method, `build-debug/review/scenes-critique.md`) scored it 17/40 and recommended slimming it down rather than removing it.

Scenes is the only place in the app to:
- hide a scene;
- mark a scene as B-roll;
- grade any scene, or many at once;
- favorite scenes by hand and run AI Favorites with review;
- trim and frame a scene at any time (SceneEditSheet).

The Wizard, Builder B-roll suggestions, the scene pickers, and the on-device ClipRanker and TasteSimilarity models all read those writes.

The rest of the screen is either duplicated elsewhere or hard to find:
- a 260 pt Analyze Batches sidebar;
- batch admin that Sources mostly already has;
- four search entry points;
- a Generate Video button that drops the grid's filters;
- actions that are only reachable by right-click, long-press or keyboard shortcuts.

## Goal

Scenes becomes one focused job: **triage and curate the project's scenes**. A grid of the active scenes, the five curation actions with visible state, one search, visible bulk actions, and nothing that belongs to Sources or the Wizard.

## Decisions (accepted 2026-12-09: the recommended option of each)

- **D1. Batch scope after the sidebar goes.**
  - Recommended: a toolbar "Showing" menu with *Active batches* (the default), *Recent*, one row per video in the project, and *Older batches…*. *Older batches…* lists superseded batches so their scenes can still be browsed.
  - Alternative: keep the per-video-type rows (Interviews, Podcasts, Fights, …) in that menu. A project usually holds 2–6 videos, so per-video rows say more.
- **D2. Generate Video.**
  - Recommended: remove it from Scenes. The Wizard owns source scoping and is one click away.
  - Alternative: keep it, and pass the exact scene ids plus the favorites-only setting through `WizardPromptHandoff` so the Wizard uses what the grid shows.
- **D3. Two AI search entry points.** "Ask" (toolbar) runs SceneSearchSheet. "Ask AI" (`.askAI`) is the page-wide assistant every screen has.
  - Recommended: keep both, but rename "Ask" to "Describe…" with the help text "Find scenes by describing them". Move it into the search field as a scope token ("Search with AI") so there is one search box.
  - Alternative: drop SceneSearchSheet and route the description through the page assistant's `scenes.` commands.
- **D4. Thumbnail click.** Clicking the thumbnail plays it inline. Only the strip under the thumbnail selects the card.
  - Recommended: single click selects anywhere on the card; Space or the play glyph plays.
  - Alternative: leave playback on click and rely on the visible bulk bar (phase 1).

## Phases

Each phase ships on its own and keeps the build green. Claude implements, builds, and drives it live on a scratch instance; the diff goes to agy Neon before release.

### Phase 1: Visible controls and honest state (no structural change)

Files: `Views/ScenesView.swift`, `Views/SceneStackViews.swift`, `App/AppStore.swift`, `App/AppStore+Projects.swift`, `Data/ProjectUIState.swift`, `ContentView.swift`, `Views/SceneSearchSheet.swift`.

1. **Selection bar.** When 2 or more cards are selected, a bar sits above the grid with the count and Favorite, Good, Bad, Clear Grade, Hide, B-roll, Add to Builder and Deselect. This needs a new bulk B-roll path, `store.setScenesBRoll(_:isBRoll:)`, with "make it so" semantics like bulk favorite. It is the visible entry point that CLAUDE.md requires; today these actions are only in the right-click menu and keyboard shortcuts.
2. **Stack badge.** Pass `action: onPickFromStack` to `SceneStackBadge` in `SceneCard`, as `ClipBrowserPane` already does. Take `.allowsHitTesting(false)` off the overlays that carry `.help` (ScoreBadge, SEQ · N, the stack badge, crowd pop) so their tooltips show. Keep it only on purely decorative layers.
3. **Filters.**
   - The Filter menu's Reset Filters calls `clearFilters()`, so it also clears favorites-only, search and AI matches.
   - Add `favoritesOnly` to `PersistedSceneState` and the project UI state as an optional field, so old JSON still decodes.
   - Show removable chips for active filters (tag, score, AI search, favorites) above the grid, matching ClipBrowserPane.
4. **Dead state.** Remove `AppStore.sceneMode` and its writes. Keep `ProjectUIState.sceneFilter` decodable but unused, or drop it if the decoder tolerates a missing key (it uses `decodeIfPresent`).
5. **Copy.**
   - The SceneSearchSheet placeholder becomes neutral, e.g. "e.g. the moment the guest laughs at the host's joke". It is chosen by the profile's dominant video type, so fight profiles keep a fight example.
   - The tag picker groups `person:` and `framed:` tags under a "People" submenu, with display names instead of raw keys.
6. **Accessibility.**
   - Remove `.focusEffectDisabled()` from the grid scroll view, or draw an equivalent focus ring, so a keyboard user can tell whether focus is in the grid or in the batch list before pressing ⌫.
   - Register the "Choose Similar Scene" action only on stacked cards.

Test: a unit test for the bulk B-roll write in `AppStoreTests`, or a Database test if a DB helper is added.

### Phase 2: Batch admin moves to Sources

Files: `Views/AnalysisBatchControl.swift`, `Views/ScenesView.swift` (`BatchInfoSheet` moves out), `Views/AnalyzeView.swift`, `Views/Sources/FileDetailsSheet.swift`.

1. Move `BatchInfoSheet`, with Edit & Re-run Analysis…, to its own file, `Views/BatchInfoSheet.swift`.
2. Each `batchRow` in `AnalysisBatchControl` gains Info…, Rename… and Show in Finder next to Pin and Delete…. The popover already has Use automatic and Compare….
3. Scenes keeps no batch admin. Rename, Info, Compare and Delete leave its toolbar and context menus.

Check: every action that left Scenes has a visible button in the Sources batch popover. Rename shows up in the Wizard source picker and the Builder clip browser.

### Phase 3: The sidebar goes

Files: `Views/ScenesView.swift`, `Services/SceneBatchFilter.swift` (+ its tests).

1. Remove `fileList` and `batchList` and the HSplitView. The grid takes the full width.
2. Add the "Showing" toolbar menu from D1. The selection is still a `Set<Int64>` persisted in `sceneRunSelection`, so saved project state keeps working. Unknown ids fall back to the active batches, as they do now.
3. Trim `SceneBatchFilter` to the cases D1 keeps, and update `SceneBatchFilterTests`.
4. Drop the batch-name filter field. The "Older batches…" list gets its own search field instead.

### Phase 4: Toolbar and handoffs

Files: `Views/ScenesView.swift`, `Views/GenerateVideoSheet.swift`, `App/AppStore+Wizard.swift`, `Views/WizardView.swift`.

1. Apply D2: remove Generate Video, or fix its scope handoff.
2. Apply D3: one search field, with AI search as a mode of it.
3. Toolbar order and weight:
   - Search (system position)
   - Showing ▾
   - Filter ▾
   - Favorites toggle
   - AI Favorites
   - the page assistant

   Target: at most 5 toolbar items, down from 7–9.
4. Apply D4 if accepted.

### Phase 5: Edit Scene finish

Files: `Views/SceneEditSheet.swift`, `App/AppStore+Analysis.swift` (`deleteCameraHint`).

1. A "Remove Hint" button beside a pinned camera hint, which calls the existing `store.deleteCameraHint`. Today that is only reachable from DispatchPlanSheet.
2. Keyboard nudging for the framing box (arrow keys move it, ⇧ moves it further), plus an `accessibilityAdjustableAction`.
3. `ScoreBadge` gets a "Score" accessibility label and help text. Its colour stays, but is no longer the only cue.

### Phase 6: Live check and review

- Drive a scratch instance by pid. The user answers the Documents and keychain prompts and confirms Team Sync is off in the copy before any clicks.
- Walk-through:
  - Open Scenes on a project analyzed more than 3 days ago.
  - Grade, clear and B-roll scenes from the card and the bulk bar.
  - Pick from a stack by clicking its badge.
  - Change the batch scope.
  - Rename a batch from Sources.
  - Trim in Edit Scene and close without applying.
- Grep the tests for every changed user-facing string before release.
- Send the diff alone to agy Neon, fix its findings, and send the fixes back for a second pass.

## Out of scope

- Moving curation into Express or the Builder. The critique found both scoped too narrowly to host it.
- Changing how the Wizard reads grades, favorites or hidden scenes.
- Team Sync schema. Grades already sync, and phase 1 adds no synced column.
