# Telestrator Editor Redesign Plan: clearer layout, curved lines and arrows

Date: 2026-11-29. Status: implemented 2026-11-29 (Claude), compiles in Debug; not seen in the app, new tests not run, no review yet.

## What the user asked for

Redo the "Draw on the picture" sheet to be easier to use (mockup approved 2026-11-29), and support curved lines and curved arrows.

## Decisions

- Tools are one strip over the picture (icon and name, the tool in hand filled). Order: Select, Arrow, Line, Free line, Oval, Rectangle, X, Icon.
- The right column is an inspector of three cards: Figures (drawing order, Undo, Clear All, drag to reorder, per-row delete; "Draw Earlier/Later" in the row's context menu and as VoiceOver actions), Selected figure (Color, Thickness, Look, Shape, Arrow head, Icon, Stays on), Timing (Picture, Draw each in, Then hold, the one-line result).
- With nothing selected the middle card is "New figures": it sets what the next drawn figure gets.
- Play sits under the picture with the frame steps and the scrubber. A thin bar under the scrubber shows the footage a moving drawing plays over (yellow, orange when the clip is too short).
- Record Voice Over is a row under the scrubber; its longer explanation is the tooltip.
- Footer: Delete Drawing alone on the left, Cancel and Save on the right.
- "Clear All" sits beside Undo at the top of the Figures card (user, 2026-11-29, after a first pass without it).
- Renamed: "Stays for" to "Then hold", "Drawing speed" to "Draw each in", "Stays after the drawing/pause" to "Stays on".
- Figures are reordered by dragging their rows (a `List` with `onMove`, `TelestratorEditor.move(from:to:)`); the up and down arrows are gone (user, 2026-11-29).
- An icon is drawn as the symbol alone, 0.9 of its box, with a dark shadow (Flat) or a glow in its colour (Neon); no box, no fill (user, 2026-11-29). This also changes icons in drawings saved before. Thickness is hidden for icons.
- The inspector is 348 pt wide and clipped; "Picture while drawing" has the card's whole width; the sheet's minimum width is 1040 pt (the first pass at 300 pt spilled over the picture and the sheet's edge).
- No space-bar shortcut for Play (it would take the key from focused controls).

## Curves

- Model: `Telestration.Figure.bend: CGPoint?` (source 0...1, clamped), kept only on `line` and `arrow`. Nil is straight; older drawings decode straight. An older app that saves a drawing drops the bend.
- Geometry (`Views/Telestrator/TelestrationGeometry.swift`): the stroke is a quadratic curve that passes through `bend` halfway (`curveControl`, `spine`, 48 pieces). `paths` uses it, so the painter, the burn-in, hit-testing and the selection outline follow without changes. A curved arrow's head lies on the tangent at its tip.
- Editor: a selected line or arrow shows square handles on its ends and a round one in the middle. Dragging the middle bends it; bringing it back onto the straight line straightens it (`handles`, `handle(at:)`, `dragging`). Shape Straight/Curved sets or clears a default bend (`defaultBend`). Arrow head on a line makes it an arrow and the reverse; on a free line it is the existing `head`.
- Tests: `ClipBuilderTests/Services/TelestrationCurveTests.swift`.

## Review (2026-11-29)

Codex could not run ("workspace routing discovery failed" on every request, also from the bare `codex exec`); a separate read-only reviewer agent read the diff instead. Ten findings, all fixed: a float-equality test that could not pass; a handle jumping to the pointer on a click (it now moves by the drag); handles covering a short figure whole (a handle reaches a fifth of the figure's length); a selected arrow's head and curve leaking into the next figure (`showsHead` / `showsCurved` read the figure); `RenderSegmentCache.rendererVersion` bumped to v17 for the boxless icon; handles drawn only with Select; reorder actions for VoiceOver and a context menu; hover on the colour swatches; a failed voice-usage fetch no longer kept; a weak test assertion. The fixes have not been reviewed again.

Second review, 2026-11-30, by the Antigravity CLI (read-only): five findings, all fixed. Picking a drawing tool clears the selection so the inspector describes the next figure; the Figures list keys rows by a stable id per figure (`rowIDs`) instead of the index; a curved arrow keeps a full-size head when its control point lands on the tip; a voice-usage fetch cancelled by Refresh is asked again; clearing the list selection keeps the drawing tool; Curved on a zero-length line no longer spends the undo step.

## Not done

- An S-shaped line (two bends), an open oval arc as its own tool.
- A rendered reel with a curved arrow has not been looked at.
