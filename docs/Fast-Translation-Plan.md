# Faster, better dub translation

December 31, 2026. Status: built, not released.

**Why it was slow.** Claude Haiku thinks before it answers unless told not to: about 20 s to translate a reel's passages and 10 to 40 s more to check them, and the words stayed grey until both were done.

**What was measured** (26 real passages, Portuguese to English, judged blind by a larger model):

- Haiku: 2 s without thinking, 18 s with a little, 55 s with its default. Mistakes: 8, 11 and 13. Thinking did not help.
- Sonnet without thinking: 5 s, a third of Haiku's mistakes (3.5 against 11 a run).
- A second try with thinking was no better than one without. A second try after the AI check changed 12 of 26 Haiku passages: 2 better, 6 worse.
- The check without thinking found 21 of 24 planted wrong meanings with Sonnet, and flagged 1 of 26 of Sonnet's own translations. Haiku flagged correct ones too often.

**What was built.**

1. Dub translation and its check never think. Dub translation is its own row in Settings › AI, with Sonnet as the default; "Translation" (captions, transcripts) is another, still on the provider's default model.
2. The new words show as soon as they are ready; the check runs after, with a small spinner on each card.
3. The check also compares a dub with the original and warns when it says something else. It never rewrites by itself. Words the user typed are not compared.
4. One second try, without thinking, only for lines with a plain fault: not translated, a number or a Dub Word missing, a line that breaks off. It is kept only when it has fewer faults. Length is left to the card's own warning and Fit button.
5. Translate Again has an AI Model… menu (the same setting as Settings › AI), and a flagged card has its own Translate Again, for that passage alone; the AI is told what the check said.
6. Shorten and Lengthen to Fit use the dub model with 1,024 tokens of thinking (without any, Sonnet missed the length more often) and one follow-up for lines that still do not fit. The AI misses a number of words, so Lengthen asks for three lengths and the app takes the one that fits best. Tested: shortened, 19 of 20 fit (before: 20); lengthened, 41 of 42 (before: 16 of 20); about 2 s instead of 10 to 14.
