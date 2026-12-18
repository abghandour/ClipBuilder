# IG Reel Parity Plan

Date: 2026-12-17 · Status: phases 1–3 built; both recipes rendered live on a scratch copy 2026-12-17 and match the posted reels (B-roll over Split not yet rendered)

Goal: the two @peacegrappler_podcast reels below come out of a recipe as they
were posted, with no hand edits in the Builder.

- Prates on Makhachev, https://www.instagram.com/reel/DgOf-5iBrKs/ (12.6 s):
  host's question full screen 0–2.9 s under a two-line Bebas Neue headline at
  the top; then the guest's answer full screen; PG Preferred captions (words
  build in, key word large, red highlight) a little above the middle.
- Chris Taco on Oliveira, https://www.instagram.com/reel/DgvqgQFBbZ7/ (16 s):
  remote interview, guest on top and host below (Split). Every 1–2 s the
  picture cuts to the talker full screen for about 1.2 s, then back to the
  split. Fight and walkout B-roll full screen. A two-line Bebas Neue headline
  just under the seam for the first 4.2 s, over the split and the B-roll alike.
  PG Preferred captions sitting just above the seam. No name tags, logo or
  end card.

## What the app already has

- Question first: the `podcast` format preset starts the first cut at the
  exchange's start and keeps the whole question plus the answer
  (`WizardPlanRules.podcastExchangeCuts`).
- Timed headline: the fixed overlay (`fixedOverlayTemplate`, start, duration)
  rides the final compositor pass, above cutaways, its words written from the
  footage and translated for each dub. `Hook Headline` (top) already matches
  the Prates headline.
- PG Preferred caption look.

## Gaps

1. Under a layout without a B-roll area (Split), B-roll is dropped:
   `LayoutRoleFiller` only fills a `.broll` area, and both cutaway paths skip
   composed cuts.
2. A layout cut holds one layout for the whole cut; nothing alternates the
   split with the talker full screen.
3. No headline template sits on the seam.

## Phases

### Phase 1: recipes and template (no code)

- New overlay template `Seam Headline` (Bebas Neue 78, centre y 0.648, 0–4.2 s).
- `Hook Title · Kinetic Captions`: preset `podcast`; headline through the fixed
  overlay `Hook Headline`, 0–2.9 s (the built-in bottom headline off).
- `Remote Interview · Hook Split`: preset `podcast`; fixed overlay
  `Seam Headline` 0–4.2 s; captions `custom:0.5,0.47`; framing Split with
  full-screen breaks (phase 3).
- Both written into InstagramRecipeImportTests as well.

### Phase 2: full-frame B-roll under a layout with no B-roll area

In `WizardPodcastTimeline.cutDocuments`, when the cut's layout has no `.broll`
area, the cut's B-roll (placed by hand or planned) is added as cover-all
cutaways (`PodcastHighlightTimeline.add`), the way speaker focus already
draws them. Layouts with a B-roll area keep filling it.

### Phase 3: Split with full-screen breaks

- `Framing.layoutBreaks` (Bool?, off when nil), `layoutBreakSplit` (seconds of
  split before a break, nil 2 s) and `layoutBreakFull` (seconds full screen,
  nil 1.2 s). Optional, so stored framings decode.
- `LayoutBreaks` (pure, tested): the break windows on a cut's clock from the
  speaker turns (a break shows one person talking the whole time), skipping
  B-roll; and the splice: the layout cut's clips cut out of each window, the
  talker cut's clips kept only inside it, the crop block split around it (no
  block = full screen).
- `cutDocuments` builds the talker cut with Speaker focus · Talker full screen
  on the same span and splices it in.
- Framing rows: a "Full-screen breaks" switch with the two lengths under the
  layout picker.

## Not covered

- The host's second camera (a wide shot) in the Taco reel: the source has one
  camera per person.
- Punch-in zooms on the Prates answer's jump cuts.
