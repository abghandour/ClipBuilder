# Nano: saved moods and Find All Moods

Date: December 24, 2026. Status: implemented, unreleased.

Suggest Passages sent the whole transcript to the AI at every press and kept
nothing. What it finds is now saved per mood.

## What was measured
Three real interviews, eight moods, 45 s reels, scored blind by another model:

| | One call per mood (Haiku) | One call for all (Haiku) | One call for all (Sonnet) |
| --- | --- | --- | --- |
| Quality /10 | 5.9 | 5.5 | 5.9 |
| Wait | ~25 s per mood | ~75 s | ~60 s |
| List price per video | ~$0.05 per mood | ~$0.07 | ~$0.24 |

So a mood is asked for on its own, and all moods at once only when the user
wants them, with the stronger model. Nothing runs during Analyze.

## Rules (`Services/Nano/NanoSavedPicks.swift`)
- Saved with the video in `nano_passage_picks`, on this Mac only (no Team Sync).
- Another mood takes its best saved passages at once. The same mood again takes
  the ones not shown yet, then starts from the best again; it never asks the AI
  while anything is saved.
- The mood's passages not in the reel are listed under it: hear, click to see in
  the transcript, + to add. Find More asks the AI and adds to that list; a reel
  that has passages stays as it is.
- Picks serve reel lengths within 1.35 times the one they were made for.
- Transcribing again drops them. Correcting words does not: they are times.
- Prompt… always asks the AI and is not saved.
- Menu: a number is how many passages are ready, "none found" an empty answer.
  Find More asks the AI for others now. Find All Moods is the AI task
  `mood_passages`, a background job that leaves the reel alone.
