# Text avoids text and faces

2026-12-16. Status: phases 1–4 implemented (uncommitted); phase 5 (preview stills) and 6 (live check) not done. See "As built" at the end.

## What the user asked for (2026-12-16)

- Every dynamically added text element gets a flag, **Avoid collision and faces**:
  - captions
  - name tags and speaker intros
  - the recipe's overlay slots and title/headline card
  - fight stats and strike text
- When the flag is on, the element moves just enough not to cover another text element or a person's face.
- An overlap is allowed for up to **1 s, continuous**. The limit is one value per recipe and can be changed.
- The flag is stored per element in the recipe. It is on for every element of every existing recipe.
- **Placement:** analyse the video first and pick the best place for each element's whole time on screen, so it doesn't move mid-video. It moves during the video only when that is necessary, or when the best single place would be too far from its own spot.
- Collisions are judged over time: two elements clash only while both are on screen and overlapping, and a face only where it is at that moment.
- **Who yields:** when two flagged elements clash, the one that appeared later moves.

## Settings (recipe keys = WizardOptions fields, all Optional)

- `captionsAvoid`, `nameTagsAvoid`, `overlayAvoid` (replaces `fixedOverlayAvoidOverlap`, which is read as a fallback), `titleAvoid`, `statsAvoid`: Bool. A missing value means true.
- `avoidToleranceSeconds`: Double. A missing value means 1.
- `RecipeMigration` writes `true` and `1` into every saved and built-in recipe once (a version bump), so the values are visible and editable.
- UI:
  - Each element's section (Captions, Name tags, Overlay, Title, Stats) gets a **Avoid text and faces** toggle where its look is chosen today.
  - The recipe gets an **Allowed overlap** stepper (0–3 s, 0.5 s steps) next to them.
  - Express's Avoid overlaps toggle becomes the Overlay one.

## How it works

1. **Measure what is drawn.**
   - Each text element becomes boxes over time. `OverlayMeasure` already does this for captions per page, name tags, overlays and stats.
   - Stats and speaker intros are added to it.
2. **Faces over time.**
   - New `FaceTrackSampler`: Vision face rectangles on the rendered picture before text is burned in, sampled about 4 times a second.
   - Faces are found after crop, reframe and B-roll, so a face inside B-roll counts too.
   - Each face box is padded (forehead to chin, plus a margin) and held between samples.
   - Results are cached by the base render's fingerprint.
3. **Plan positions** (new pure `TextAvoidance`, tested, with no video):
   - Elements are placed in the order they appear. Each one sees the faces and the already-placed elements as obstacles over its time.
   - Unflagged elements and the brand (logo) are obstacles that never move.
   - For each element, the best single place is the one with the least total clash time beyond the tolerance, then the shortest distance from its own spot.
   - Candidates are an up/down search first (keeping alignment); left/right only for name tags, staying in their corner's half.
   - If that place is clear of clashes longer than the tolerance and within a distance limit (15 % of frame height), it is used for the whole time.
   - Otherwise the element is split at each clash longer than the tolerance. Each part gets its own nearest clear place, and the element returns home after the clash.
   - Parts shorter than 0.5 s are merged with a neighbour, so nothing flickers.
   - A clash shorter than the tolerance is ignored.
   - Nowhere to go: the element stays, and the log says why, as `OverlayAvoidance` does today.
4. **Apply.**
   - The plan becomes per-part position changes on the overlay blocks and caption pages in the render and in the editable timeline document, so the Builder shows the same result.
   - Mid-video moves are cuts, not slides. A slide could come later.

## Phases

0. Check where the wizard has the base picture before burn-ins, and the cost of face sampling per reel (target under 2 s for 30 s).
1. `TextAvoidance` rules and tests: temporal clash, tolerance, later-one-yields, single place versus split, distance limit, merging.
2. `FaceTrackSampler`, its cache and tests on fixture frames.
3. Settings, migration and recipe UI. The existing overlay toggle maps onto the new one.
4. Wiring into `WizardEngine`, replacing `clearOverlayOverlaps`: captions, name tags, overlays, title and stats. The document gets the same positions.
5. Preview (`RecipeSnapshotCache`, step 4 stills) uses the same plan for the still's moment.
6. Live check on a two-person interview with captions, name tags and a title.

## Open

- Captions move as whole pages. A page never splits mid-page; it takes one place per page.
- Name tags pinned to a person (per-person tag position) still avoid faces, but never move onto the other half of the frame.

## As built (2026-12-16)

- **Keys:** `avoidCaptions`, `avoidNameTags`, `avoidOverlays`, `avoidTitle`, `avoidStats` (Bool?, nil = on) and `avoidToleranceSeconds` (Double?, nil = 1 s, 0–5 s, 0.5 s steps). Threaded through `WizardOptions`, step-2 options, `AIRunSettings`, `AISettingsPreferences` (`wizard.avoid*` defaults), presets, Express settings (`MiniWizardSettings.textAvoidance`) and the preset bridge. An unset value and "on" are the same (stored as unset). Rules and helpers: `Services/TextAvoidance.swift`.
- **Migration (deviation):** built-in recipes state the values (`RecipeStarters.baseline`), and so does every recipe saved from now on. Existing saved recipes are not rewritten: unset reads as on and 1 s.
- **UI:** each element has its own "Avoid text and faces" switch row under its settings (captions, name tags, overlay, action overlays or strike stats; the title under Branding in the Full wizard; Express has no title card). One "Allowed overlap" stepper row follows, in the Full wizard and in Express (and so the Rough cut sheet). The old overlay "Avoid overlaps" toggle is gone; `fixedOverlayAvoidOverlap` is still read.
- **Rules (user choices 2026-12-16):** the face box is the face, a little above the brows to below the chin: text may cover hair. Name tags may slide sideways as far as the other side of the frame, and never move farther than 22 % of the frame height (`Settings.cappedDistance`); with nowhere that near they stay and the log says so.
- **Faces saved by the render** (since January 1, 2027; analysis measured the whole video before): `SourceFaces` / `SourceFaceTrack`, table `source_faces` (local, never synced, keyed to the file's content fingerprint). A render measures the stretches it shows that are still missing, at 4 samples/s, and saves them.
- **One pass:** `MultitrackRenderer.render(burnInPlacer:)`. Once framing is settled, the renderer describes where each picture lands (`pictureGeometry`, `PictureGeometry.Plan`: free crops, static area windows, area camera paths in rect mode, FitComposer fill/blurred fill, cover cutaways, ordinary fit with wide bands). Faces come from the saved track for original videos, and from the framed picture file itself for Center Stage and area intermediates (identity onto the canvas). `ClipTextPlacement` places the text and the render burns it in. A picture drawn another way (an area path with a transform or fighter focus, a reaction filter) makes the render draw clean, and the old second pass runs.
- **Measured** (take 630, 46 s, cold render cache): off 8.0 s; two passes 15.1 s; one pass 8.4 s. The two ways gave the same moves.
- **Reel-wide overlay:** `clearOverlayOverlaps` runs when `avoidOverlays` is on, vertical-only against text, without faces. Each cut's text treats the placed reel overlays as obstacles.
- **Not done:** the editable document keeps text at home; preview stills; a moving stretch that needs two different places (a tag blocked over 2.0–4.8 s because the face moves within it).
- **Diagnostic:** `TextAvoidanceDiagnosticTests` (CLIPBUILDER_AVOID_DB / _TAKES / _REPORT, optional CLIPBUILDER_AVOID_DEBUG for geometry and face lines) renders off, two passes and one pass from a cold cache.
