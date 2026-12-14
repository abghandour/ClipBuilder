# Transcript Sheet UX Plan

2026-12-14 · Status: implemented, uncommitted (all four phases; checked live on a scratch copy)

Source: agy Gemini Neon critique of the Transcript sheet (20/40),
`build-debug/review/transcript-sheet-ui/review.md`, mockups in the
session scratchpad. File: `ClipBuilder/Views/TranscriptSheet.swift`,
`TranscriptFindRow.swift`, `TranscriptEmphasisStrip.swift`,
`NewTranscriptControl.swift`, `Components.swift` (TagChip).

## Phase 1: looks only

- Language pills use short labels (PT spoken, EN, PT-BR; region only when
  two share a language), so the toolbar keeps its button titles at 1330 pt.
  The title summary uses the same labels. The menu fallback names what is on.
- Toolbar has a middle tier: Tools and Cleanup Cuts drop titles first;
  Fix Speakers and Edit Text keep theirs longest.
- `transcript-pick` reads "Pick" everywhere (TagChip and Show menu); tag
  chips carry a play glyph.
- The row speaker pill shows a menu chevron. Ungrouped, a run's repeated
  speaker reads as quiet text; the pill marks each turn.
- Speaker filter pills: neutral capsule, colour dot, readable count.
- Hairline between rows (not inside a grouped run).
- Q&A exchange bracket shows ungrouped too.
- Emphasis "Off" words are dimmed, not dotted (dotted = doubtful word);
  the strip legend uses the glyphs it draws.

## Phase 2: edits and duplicates

- The toolbar stays while editing; the edit bar moves to a footer at the
  bottom (summary, Show what changed, Discard…/Stop Editing, Apply).
- Discard asks first. Done is a plain button with no Return shortcut; with
  changes it opens the existing discard/apply dialog instead of greying out.
- The title bar drops its own New Transcript button (the Version menu has
  it; progress still shows while transcribing).
- The "attributed by hand" notice is plain language and can be dismissed;
  Fix Speakers carries the count as a badge.
- Kept: the ✕ close button (app-wide modal chrome, Escape).

## Phase 3: emphasis and filters

- Emphasis… shows only on the hovered or selected line, or where the line
  has marks or unapplied emphasis ("Emphasis on N words").
- Doubtful N is a button that filters to doubtful lines; Clear filters
  appears while a Show or Speaker filter is on.

## Phase 4: panel and keys

- Clicking a line selects it: the panel shows its frame (paused), the line,
  Play line, speed, Who says this line and Caption Emphasis, without playing.
- The panel can be hidden and shown again (fixed width, no split view:
  split views in panes have crashed AppKit layout on macOS 27).
- With the list focused: Space plays/stops the selected line, Up/Down move
  the selection. Command-E toggles Edit Text.
