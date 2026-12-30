# Nano step 3: a simpler "Your reel" column

December 30, 2026. Status: built, not yet reviewed or released.

As built: holding a card's top line (0.18 s, or moving it) folds every card to one line around the pointer in 0.2 s; only then does the passage follow the pointer, and the other rows move over to open a gap (`NanoReorderLayout`, `NanoReorderList`). Asked for by the user after trying the first version. Clicking a B-roll's badge selects it; the words show only its coloured line. Clicking a card lets go of selected words and B-roll. The cards are `NanoReelCards`, drawn by `TranscriptQAWordPanel` through `TranscriptCards`.

**Do we need the Passages / Words & B-roll toggle? No.** Neon and I each reached this without seeing the other's answer. Both views show the same passages: one hides the words, the other hides reorder, remove and warnings. One list can do it all.

## Pictures
In `/Users/abghandour/repos/ClipBuilder/build-debug/review/nano-step3-1230/`:
- **Recommended mix:** `combined-1.png` (normal), `combined-2.png` (words selected for B-roll), `combined-3.png` (five passages, folded), `combined-4.png` (English)
- **Mine:** `claude-1.png`, `claude-2.png`. **Neon's:** `neon-1.png`, `neon-2.png`

## One list instead of two views
- Each passage is a card with its number, speaker, length, B-roll badge, ✕ and all its words.
- Drag across the words to add B-roll, even across two passages. Drag the card's top line to reorder. Click the top line to adjust its start and end in the transcript.
- A warning sits on its own passage, not in a list below.
- With 5 or more passages, a button folds the cards to one line each (Show Words / Hide Words). Cards also fold while you drag one.

## Dropped or shown only when needed
- **"Every passage makes sense" and Check Again:** hidden when all is fine. The row returns with Check when a passage changed, was never checked or has a warning. You lose re-checking a reel that is already fine.
- **Speaking time:** only with two or more people, on one line at the bottom. With one person it repeats the reel's length.
- **"Drag a row to reorder…":** goes away. One short hint about B-roll stays at the bottom.
- **"Portuguese only" row:** goes away. With one language there is no language row at all.
- **English cards:** "Same as the original" goes away, and "Makes sense" becomes a green ✓.

## Moved
- **Languages** goes up beside Suggest Again, and the tabs use the full width.
- **Length** becomes one row: 0:34, the bar, "4 s over", "of 30 s". The colors stay the same.
- **Clear** moves to the bottom as "Clear Reel", away from Play. Undo still brings the reel back.
- **The AI model gear** becomes "AI Model…" in Suggest Again's menu.

Nothing else is lost: moods, Find More, passages found but not used, whole clips and all B-roll editing stay.

## Build order
1. The single list, with B-roll, reordering, warnings and folding. This is the largest and riskiest part, because dragging words and dragging cards must not get mixed up.
2. The header, the length row and the bottom row.
3. The check row, speaking time and the English cards.
4. Run the tests, then try it in the test copy: one, two and three languages, a whole clip, and B-roll across two passages. Nothing is bought.

Saved reels don't change. The left column and the other steps stay as they are.
