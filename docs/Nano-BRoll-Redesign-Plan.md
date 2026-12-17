# Nano: B-roll made in the reel's transcript

2026-12-16. Status: accepted by the user 2026-12-16. Implemented (uncommitted); live check pending.
Mockups: `build-debug/review/express-redesign/claude/broll2/screenshots/R1`–`R4`.
Replaces the interaction in `Nano-Quick-BRoll-Plan.md`. Its render path stays.

## Rule

- Selecting text in the source transcript (left) adds or removes reel words.
- Selecting text in the reel's own transcript (right) makes B-roll. It is the only way to make one.
- There is no reel timeline, no cutaways, and no Add B-roll mode. An earlier proposal with a lane and nested cutaways was rejected.

## Reel column

- Shows the reel's transcript (`NanoReelTranscript`): the kept words of each passage, in reel order and on the reel clock.
- Each passage's first line reads "2 · Raoni".
- Each passage has a number badge and a ✕ to remove it.
- A drag can cross speakers and passages. The strip then shows "4.1 s · 2 speakers · passages 1–2", Add B-roll…, Play and Clear.
- Clicking a B-roll's coloured words selects it. The strip shows Edit…, Change Scene…, Remove and Done.
- Play plays each passage part of the selection in turn.

## Editor (one window)

- Library on the left.
- On the right: the picked footage plays (muted) together with the reel's voice.
- Under it, a filmstrip trim with yellow ends (drag the middle to slide it), with Start, End and On-the-reel readouts.
- "Covers on the reel" shows the covered words, with ✂ at a cut.
- The words follow the footage: the B-roll lasts as long as the trimmed footage, never past the reel's end.

## Model (deviation from the proposal, same behaviour)

- The proposal stored B-rolls on `NanoDraft`. Instead, each B-roll stays stored as one `BRollCut` per passage it touches, so render, save and Open In are unchanged.
- The pieces of one B-roll share the new optional `BRollCut.spanID`. Old reels need no migration.
- `NanoBRollRules.reel` reads them back as `NanoReelBRoll` (reel start, length, footage in).
- `applying` writes them back out, with the footage running on across a cut.
- `placing` cuts away whatever lies under a new B-roll; the later part keeps its footage position.
- `made` creates a B-roll; `trimmed` and `replacing` change one.

## Not done

- Live check of the new column and editor: the UI driver's CGEvent clicks hung on 2026-12-16.
