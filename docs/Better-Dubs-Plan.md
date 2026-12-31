# Better dubs: words, voice and lip sync

December 30, 2026. Status: parts 1, 2 and 4 built and reviewed by Neon (six rounds, the last one clean). Part 3 run December 30, 2026 (615 credits); its three ideas became switches (part 5), built and reviewed by Neon (5, 2, 0 findings). The two voice switches were tried with paid voices on December 31, 2026 (593 credits estimated, 285 charged) and the user accepted them as they are.

Pictures in `/Users/abghandour/repos/ClipBuilder/build-debug/review/dub-quality-1230/`: `1-step3-words.png`, `2-step4-before.png`, `3-step4-listen.png`, `4-dub-words.png`. Neon's own step 4 is `neon-step4.png`; my first version is in `first-draft/`.

**ElevenLabs instead of the Mac?** Translation: no. It sells none by itself, only inside a finished dub ($2.20 a minute, no control of the timing). The app's AI replaces the Mac translator for dubs. Room sound: yes, tested first (about $0.12 a minute).

## 1. Never pay twice (first, no new screens)
- Today, changing a dub line's words overwrites the voice you paid for; changing them back buys it again. Every paid voice will be kept, and going back is free.
- One check decides what is already paid: voices, lip sync (also with Mac voices), and what your team shares. Nothing paid is translated or re-voiced unless you ask.

## 2. Better words (pictures 1 and 4)
- Today a dub takes the Mac's translation first, line by line with no context. That is likely how "faixa branca" became "white band".
- The AI gets the whole passage: who speaks, seconds and pauses per line, what is said around it, and your Dub Words. It also handles sentences cut by a clip, so there is one translation, not two.
- Dub translations get their own place. Today they are written in with the transcript's.
- Dub Words: one list per profile of terms and names in each language, opened from step 3 and Settings. Suggestions run in the background and you choose which to keep. Used by every kind of dub, not only Nano.
- Words you typed always win. Translate Again says first what it would cost. If the AI fails you are told, and can use the transcript's translation.

## 3. Two short tests, before more screens
- **Room sound:** two clips, ElevenLabs against this Mac (free; left about 15% of the voice in my trial). ElevenLabs returns only the voice, so the room is the original minus that voice; Neon expects traces of speech to remain. You listen and decide.
- **Delivery:** three lines with their neighbours as context, and three with tags such as [laughs], which need a newer ElevenLabs voice model than the app uses. A few hundred credits; I ask first.
- **Result, room sound:** the Mac wins. Its voice matches the recording's waveform (1.00 and 0.95), so taking it out leaves the room; ElevenLabs returns a remade voice (0.10 and 0.29), so subtraction fails and a filter leaves speech in the quiet clip.
- **Result, delivery:** Eleven v4, which the app already offers, took both context and tags. It charged about half a credit a character; the app estimates one.

## 4. Listen before lip sync (pictures 2 and 3)
- Step 4 gets Make Voices with its price, then the dub plays over the framed video, with a play button on every line.
- Click a line for Edit Words or Say Again. Only that line's voice is paid. Lip sync is bought at Generate; changing a line after that means paying again for its passage.
- Quiet or rushed lines are marked from the sound itself, free and in every language.
- It takes the place of the Dub Review window for Nano. Generate still works without listening.
- **Built December 30, 2026.** Every voice made for a line is kept, and going back is free. Tried with free Mac voices; Say Again was only tested with a stand-in for ElevenLabs. Pictures of the app: `build-debug/review/dub-listen-1230/`.

## 5. Only after that, if still needed
- **Keep room sound: built December 30, 2026.** A switch under Dub (Express, full wizard, recipe editor, Builder) saved in the recipe, and per reel in Nano's step 4. Off by default, free on this Mac, heard in step 4's player. Bursts the voice removal misses (laughs, first words) are held down to the room's level.
- **Match the conversation and Expressive voices: built December 30, 2026.** Two switches beside it, Eleven v4 only, off by default; per reel in step 4's Delivery menu. The first sends the reel's lines around each one. For the second the AI picks tags once per line and keeps them; a line without one keeps its plain voice, and tags are never in captions. Each way of saying a line is its own kept voice, so going back is free. Builder keeps the choice of a dub but has no switch.
- The Eleven v4 estimate stays at one credit a character: ElevenLabs lists it at the price of Multilingual v2 ($0.08 per 1,000). The test was charged half; its pricing page says plans have their own rates.
- "Sounds like" spellings for names, set per language. Captions keep the real spelling.
- Transcribing the finished voice to catch wrong words. Short lines and names give false alarms, so listening comes first.
- B-roll or the other person listening over leftover quiet, in one dub only. The largest job of all, and lip sync is still paid under it.

## Rules
- Each part is usable alone and tried on the Alice and AILIN reels with free Mac voices. I ask before spending anything.
- Neon reviews each part's code when you ask, or before a release.
