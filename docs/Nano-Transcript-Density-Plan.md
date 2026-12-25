# Nano transcript density

December 24, 2026. Status: implemented, unreleased.

Step 3's transcript shows more words at the same text size and is easier to
select in. Claude and Neon each proposed layouts; the user picked two and a
toggle between them. Express and the Your reel panel keep the old layout.

## The two layouts

- **Names**: speaker, turn length and time in a margin beside the words.
- **Colors**: the words in their speaker's color, the initials in a circle
  where the speaker changes. Name, time and length are in the tooltip.

The Names / Colors toggle (two icons; Colors is the default) sits beside the
Transcript title and is remembered
(`nano.transcriptLayout` in UserDefaults, for the whole app). Speaker colors
are the app's own, softened for running text (`SpeakerColors.pastel`).

Both: normal word gaps, no gap inside one long answer, 120 words per line
instead of 60. The review chips' row became one "N to review" button.

## Selecting

| Action | Result |
| --- | --- |
| Drag across words | Adds a passage (as before) |
| Click a word | Selects it and goes there (as before) |
| Double-click | Selects the sentence |
| Triple-click, or click the margin | Selects the turn |
| Drag down the margin | Adds whole turns as one passage |
| Shift-click | Extends the selection, or the selected passage |

Clicks only select: Add Passage or Return puts them in the reel. The footer
shows the length while dragging.

## Code

`Services/Nano/TranscriptDensity.swift` (layout, turn and sentence rules, short
names), `Views/TranscriptQAWordPanel.swift` (`layout`, `onSelectRange`),
`Views/Nano/NanoTranscriptColumn.swift` (toggle), `NanoReviewButton`,
`AppStore.nanoSelectWords`.

## The strip under the transcript (December 24, 2026, built, unreleased)

- Selected: the last words left out in grey, the first words kept, Play with
  the length, the last words kept, the next words left out. Arrows beside each
  end move it a word; Option-click, a sentence. Then Remove, Remove from Reel
  or Add Passage.
- Too narrow for the words: Start and End with the same arrows.
- The reel's meter marks the target length and previews what the selected
  words would make it. The page footer has no second meter.
- Files: `Views/Nano/NanoCutStrip.swift`, `Services/Nano/NanoCut.swift`.
