# Voice Clone Picker Plan

2026-12-14 · Status: all five phases implemented (agy neon reviewed); phase 5 judges noise, music and crowd, not clipping

Source: agy Gemini Neon critique of the clone sheet and the People page's
ElevenLabs voices list (18/40), `build-debug/review/voice-clone-ui/review.md`;
mockups in the session scratchpad (clonemock). Idea from the user: steer
the clone to the best footage of the person, list it, let them pick,
sorted by the app's suggestion.

## Phase 1: picking rules and plumbing (no visible change)

- `VoiceCloneSampler.candidates`: every clean stretch of the person, per
  video, with why it qualifies (set by hand, sure, unsure), its speaker
  confidence, whether its edges were trimmed for another voice, its length,
  the transcript words under it, and whether the default pick takes it.
  Videos ordered as today: the video being dubbed, then the most clear speech.
- Default pick stays on one video when that video gives 60 s or more (a
  second room or microphone blurs the voice); it still tops up from the next
  video below that.
- Videos where the person has only lines set by hand (no speaker turn
  named them) count.
- `VoiceCloneWork.loadCandidates`: read-only, off the main actor, no ffmpeg:
  candidates plus the names of videos with the person that are on Google
  Drive only.
- `startVoiceClone` takes the clips the user picked and a voice name; with
  none it picks as before.

## Phase 2: the voices list (People page)

- The voice used for dubs first, marked; confirmed voices by use, then
  newest; guesses in a collapsible "Possible matches" section with
  Not Theirs for All. "No dub voice chosen" when confirmed voices exist but
  none is used.
- Each row says where it came from (Clip Builder or ElevenLabs), when, and
  how often it has been used.
- Unassign, Replace with New Clone…, Delete from ElevenLabs… in a visible
  ••• menu; trash leaves the row.
- ▶ plays ElevenLabs' own sample when the voice has one; else the preview
  phrase, with the credit use said on the row, not only in a tooltip.

## Phase 3: the clone sheet becomes a clip picker

- Clips grouped by video (best open, others collapsed), each with ▶, first
  words, time, length, and its reason chips; checkboxes start at the default
  pick. Seconds meter against the 10 s minimum and 2 min target, Hear
  Selection, Reset. Warnings: several videos, unsure speaker, Drive-only
  videos, under 10 s (Clone disabled, says why).
- New clone or Replace an existing Clip Builder clone; editable name.
- Remove background noise keeps its caption, with a suggestion from the
  video type.
- The clone still runs as a background job after the sheet closes.

## Phase 4: where a clone came from

- Save the source videos, seconds and noise setting per clone (Optional in
  the profile) and show it on the row and in the Replace warning.

## Phase 5: measured audio quality

- During analysis, not in the sheet: speech-to-noise, music or crowd
  (SoundAnalysis), clipping and loudness per speaker turn, cached; used to
  rank clips and to suggest noise removal.
