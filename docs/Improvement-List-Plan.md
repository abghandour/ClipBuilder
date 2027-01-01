# Improvement list, December 31, 2026

Status: done January 1, 2027, not committed. All items built; 21 and 27 in part (Express stays until its fight tools are in Nano; the larger speed work is in Performance-Todo.md). Tests pass, Neon round 13 found nothing. Approved by the user on December 31, 2026: items 1-8, 10-13 and 15-29 of the
combined Claude and Neon list. Left out by the user: 9 (team: what a teammate replaced) and 14 (link reels to posts).

Order of work (safety first), then tests for every item, then the full suite, then Neon rounds until clean.

## A. Money and work that can be lost
- [x] 2 Analysis stops on an AI failure, keeps its checkpoint, says how to resume
- [x] 3 Lip sync kept on Timelines export, and shown
- [x] 1 Paid answers saved before cancellation; no second purchase after a saved take; ask when a teammate's take can't be downloaded; dub edits and the voice model shared with the team; free voice samples
- [x] 7 Reels missing music or captions are marked; shared Drive downloads stop only when nobody waits
- [x] 8 Unreadable files set aside, not overwritten; dub files per profile; profile closed before deletion
- [x] 6 Nano keeps the title per video, waits for the last save, keeps the rough cut
- [x] 5 Ask before quitting while work runs; child tools ended
- [x] 4 Daily library copy, seven kept, restore in Settings

## B. Wrong or confusing information
- [x] 10 No quality number, Publish always shown, one thing worth a look
- [x] 11 Instagram numbers say their date; no invented zeros; plain advice
- [x] 12 Plain messages
- [x] 13 Publish window: language, account per language, connect and cover in place, AI-made box, sleep warning

## C. Time saved every day
- [x] 15 Exports cards
- [x] 16 Drive videos in Nano
- [x] 17 Sources: find, table, hidden files, project names
- [x] 18 Notification when long work ends
- [x] 19 Monthly paid cost, limit, estimates from real charges
- [x] 20 Several reels from one interview
- [x] 21 One way into the wizard
- [x] 22 Scenes cards
- [x] 23 Timelines toolbar, All Timelines
- [x] 24 Results guide Nano's Suggest (from the stored Instagram posts, because item 14 is not built)

## D. Tidying up
- [x] 25 Settings order, Accounts
- [x] 26 Recipes, People, sidebar
- [x] 27 Storage and speed
- [x] 28 First-time setup
- [x] 29 Developer file, test settings, real try before stable

## Limits that hold throughout
- Supabase `schema_version` stays 18; no new server column. Anything shared with the team must fit the existing documents.
- No paid service is called while building or testing.
- `scripts/release.sh` and `scripts/make_pkg.sh` are not touched.
