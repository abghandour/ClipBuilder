# Dubs that end before the speaker does

December 30, 2026. Status: built and reviewed (Neon, five rounds), not released.

**Problem.** A dub line shorter than the original left the speaker gesturing in silence. The fit only ever sped a voice up; a short one played from the line's start and the quiet fell at its end. Lip sync redraws the mouth, never the hands.

## Built
1. **Slower.** A voice that ends 0.35 s or more before the original does is slowed, never below 0.9× (`DubPacing`).
2. **Phrases in their places.** The voice is cut in its own pauses (0.15 s or longer) and each phrase moved to where the original has said as much of the line, beside the original's nearest pause. Never past the original's last word, never more than 0.9 s of quiet added in one place unless the original pauses longer.
3. **Lengthen to Fit** on the cards of Nano's step 3, beside Shorten to Fit: the AI says the same more fully, adding no facts. The words can be edited or taken back. New translations of cut sentences are also asked to last about as long as the original.
4. **Warning** in step 3 and while typing: "About 1.4 s too short: the speaker goes on moving with nothing said." Shown for 1 s or more that is also 15% of the speech. A line with no pause of its own is measured against the original's pauses too, since it cannot be spread over them.

## Choices
- The paced voice is a file of its own in the dubs cache (rate and stretch stay 1), so the mix, captions, Builder and lip sync hear the same thing. No voice is bought for it.
- `DubLine.pacing` is optional; reels made earlier read as before.
- **Paid lip sync is kept.** Where a take on this Mac already holds the unpaced voice, the reel keeps that voice (`LipSyncTakes.keepingPaid`). A clip dubbed before this is paced once its words change.

## Not built
- Trimming quiet that is still left, in the dubbed version only.
- Recordings whose camera cuts are already in the file: telling Sync Labs which parts show a listener.
