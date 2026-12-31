# Sources right column, simpler

2026-12-31 · Status: implemented, uncommitted (tried live on a scratch copy)

Combined from two proposals, Claude's and agy Gemini Neon's
(`build-debug/review/sources-column-1231/`), approved by the user.
Replaces the inspector layout of `Sources-Inspector-Plan.md`; the steps, the
redo questions and File Details are unchanged.

## Layout, top to bottom

- Player; file name with a ⋯ menu (Rename with AI, AI Details, Redo All Steps);
  one line of facts; Type and Language side by side.
- One message when the file needs something, with one button (`FileAttention`,
  pure rule with tests): not analyzed yet, a step outdated or missing, several
  steps, the type changed, a stopped run, or what is running now. Nothing owed,
  no message. It replaces the footer's Analyze button and the orange reason lines.
- People with first names (faces only when they do not fit), Transcript with its
  review state and Edit…, then Fight Action for fights (`FileSummarySection`).
- Analysis, folded to one line; open it for each step and its redo, Eye contact
  (was Gaze) and the saved analyses. The choice to keep it open is remembered.
  An analysis chosen by hand is named even when folded.
- File Details… (Command-I) as a quiet line.

## Words

"Predates the current pipeline" became "Made with an older version of the app",
or "Made from another version of the transcript" when that is the reason.
"Set n of m" is "Version n of m"; "batch" is "saved analysis" in this column.
