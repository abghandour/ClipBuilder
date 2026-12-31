# Transcript window, simpler

2026-12-31 · Status: implemented, uncommitted (tried live on a scratch copy)

Combined from two proposals, Claude's and agy Gemini Neon's. Pictures:
`build-debug/review/transcript-simple-1231/combined-*.png`.
Files: `TranscriptSheet.swift`, `TranscriptFindRow.swift`,
`ModalCloseButton.swift`, `TranscriptTranslationRows.swift`.

## Layout

- Title row: close, file name with the version menu under it, Edit Text,
  Tools, Done.
- Find row: Find, Filter, Topics, Doubtful N with its arrows, Languages.
- No Q&A or Topics tabs (user, 2026-12-31): Express has the same Q&A review,
  Topics is a menu that jumps to a topic's first line. The exchange brackets
  stay. The exchanges notices went with the tab; Sources and Express run them.
- Filter holds the speakers and the old Show menu. It names what is on, with
  a clear button beside it.
- Languages holds show/hide, the review mark and adding a missing language.
- Tools holds Fix Speakers with its single steps and undos, Cleanup Cuts,
  topics, proofreading, corrections, caption export and Revert All. A badge
  counts cuts waiting for a decision.
- Notices sit above the lines, not over the player.

## Lines

- The speaker's name shows when the speaker changes. On a run's later lines
  its place is empty until the pointer or the selection is there. Group by
  speaker is gone: every line plays on its own.
- Text starts close to the edge: the time column is as wide as the times.
- Start time only; the tooltip has the range. Play is faint until needed.
- "Check", Tags and Edited sit under the time. The ways back from an
  edit show under the text of the selected line.
- Language codes show with three languages on show, with one of several on
  its own, and while editing (`showsCodes`).

## Also fixed

- Tag counts in the filter counted translations as lines.

## Topic names (user, 2026-12-31)

The segmenter's titles were loose keywords. `TopicNaming` asks the AI once per
transcript (task `topic_names`, Sonnet, no thinking), the first time it is
opened, as a quiet background job. English titles; a subject over several
parts is listed once. Names are stored in `topic_ranges.title`, so they sync,
and stay when topics are found again over the same stretch. Until then, or
without AI, the menu shows each topic's first words.
