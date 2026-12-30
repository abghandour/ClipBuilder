# Nano: passages for each language

Date: December 29, 2026
Status: implemented (phases 1 to 5), not released; not run with ElevenLabs voices or lip sync

Decisions
- The original gets the cut-sentence warning, and only the warning: its cuts never change by themselves.
- A dub cannot have a passage the original does not have. It can leave one out.
- A recipe with Dub off still makes the original only. The project's (else the profile's) languages are listed in step 2, switched off, one click away: a recipe that does not dub never starts buying voices by itself.
- Passages checked in Nano are used as they are: `DubClipExtension` (whole sentences, quiet room) stays automatic for Express and Full only.

Data
- `neo_reels.languages_json` (local, never synced): `added` dub languages, and each language's `edits` by passage id. `clips_json` stays the original's passages, so older reels open unchanged.
- A dub's passages are worked out from the original's: same, suggested (whole sentences), custom, matched to the original, or left out (`NanoLanguageCuts`).
- Generate freezes one list per dub language into the saved take (`WizardPlan.languageClips`). Try Again and queued reels use that same take data.
- `DubVersionCheck` runs on every dub before it renders, so before Sync Labs is asked for anything.

Goal: you pick the languages first, check the passages in each one, and every version is cut, dubbed and lip-synced only from its own passages.

Your screenshot shows why: passage 1 ends on "porque eu acordava- Exaustão", a broken sentence in any language.

## The two proposals
In `/Users/abghandour/repos/ClipBuilder/build-debug/review/nano-languages-ui/`:
- **Mine:** `claude-1-languages.png`, `claude-2-passages.png`, `claude-3-preview.png`
- **Neon's:** `neon.png` (three screens, stacked)

Neon worked without seeing mine. We both kept the four steps, chose languages in step 2, and put a tab per language in step 3.

## What I recommend: a mix
**Step 2, Recipe: choose the languages**
- A "Languages for this reel" list with Add Language. It starts from this reel's last choice, then the recipe's own list, then the project's, then the profile's.
- Each language shows whether its voices are ready (mine).

**Step 3, Transcript: check each language**
- Tabs such as Portuguese 0:14, English 0:12, Spanish 0:14 with a warning count. The length meter follows the open tab.
- Each passage shows the words that will be spoken, the original words, and whether it makes sense. Neon adds two good things: the meaning in your language, and whether the speech fits the time.
- You move the start and end on the original words, because translations have no word times. The translation appears under each line (mine).
- Dubs start with ends suggested at whole sentences, clearly marked. "Match Original" undoes that.
- Words & B-roll, Suggest Again and the start and end arrows stay (Neon).

**When you change the original later**
- Languages you haven't touched follow it. Ones you adjusted stay, marked "Original changed", with Keep Mine or Match Original.
- Adding, removing and reordering happen in the original's tab. A dub can leave a passage out.

**Step 4, Preview**
- One large preview with a language switch (Neon), and a warning for any passage still to check, with a button to fix it (mine).

## How versions never mix
- Generate freezes a separate passage list for each language. Try Again and queued reels use the same frozen list.
- Each version gets its own cut, voices, captions and lip sync. Before anything is sent to Sync Labs, the app checks that every line belongs to that language and lies inside its passages. If not, that version stops and nothing is paid.
- Passages you checked are never changed again while rendering. If a voice runs long, you see it in the dub review.

## Build order
1. Separate passages per language: saving, undo, the frozen lists and the safety check, with tests. Reels you already saved open as they do now.
2. Language list in step 2.
3. Language tabs and adjusting in step 3.
4. Translation and the "makes sense" check: one background AI call per language when you open its tab, remembered afterwards.
5. Step 4, then a real reel in three languages.

## Good to know
- "Makes sense" is an AI opinion. It warns you but never blocks Generate.
- The speech length is an estimate until the voices are made. Voices are bought before the dub review, as today; lip sync comes after it.
- This builds on the dub fix that isn't committed yet. That fix stays as the automatic behavior in Express and Full.

