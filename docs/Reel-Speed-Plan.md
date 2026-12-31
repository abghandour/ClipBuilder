# Reel speed: up to 1.2 times, dubs included

December 31, 2026. Status: built, tried on a test copy, tested and reviewed by Neon until clean.

## Decided
- Speeds: Normal, 1.05, 1.1, 1.15 and 1.2. No 1.3 for now.
- Languages may end up with different lengths. A dub is never rushed to match another.
- ElevenLabs is not used: it speeds up only the voice, and each change is paid again. The Mac does picture and sound together, free, at the same pitch.

## How it works
- Speed is the last step on the finished picture and voices: after cuts, dub, lip sync, captions and titles; before music and speech polish. Music keeps its tempo.
- Changing it never buys voices or lip sync again.
- Bumpers, intro and outro cards and slow motion keep their own speed.
- A reel is always made from its normal-speed version, never sped up twice.

## Looking and sounding natural
- No line is made faster than the chosen speed. A dub line already that fast stays as it is; one already 10% faster gets only the rest.
- The speed changes at a cut or between two lines, never inside a sentence that must stay slow.
- Inside one shot the change is eased over about half a second, on the faster side, so hands and heads do not jerk.
- A fast stretch under 1.5 seconds between slower ones is not sped up on its own.
- The original language has no rushed lines, so all of it gets the chosen speed.

## Where
1. **Making a reel:** Speed in the recipe, Express and the full wizard; per reel in Nano's step 4, heard in its player, with each language's own length. Off by default.
2. **After:** "Change Speed…" on a finished reel in Exports makes a copy and keeps the original. Music already in the file speeds up with it.

## Order of work
1. The rule and the last step, with tests.
2. The setting everywhere; Nano step 4 with its player and lengths.
3. Subtitle files and "Already made" follow the speed.
4. Change Speed in Exports.
5. Builder: a sped-up reel opened there keeps its speed.

## Check at the end
- Picture and sound stay in step, no clicks where the speed changes, nothing bought, lip sync still used.

## As built
- The app stretches the sound itself (ReelSpeedSound). FFmpeg's and Apple's own stretchers drifted up to 0.3 s or clicked where the speed changes.
- Controls: Speed in Nano step 4, Express, the full wizard and recipes; a Speed section in the Builder's inspector; Change Speed in the More menu of an export.
- Change Speed makes a copy and keeps the original. That copy speeds up its music too, since the music is already mixed in. A reel that was already sped up is refused.
- The Builder's timeline and previews stay at normal speed; only the export is faster.
