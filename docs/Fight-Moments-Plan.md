# Fight Moments Plan

Date: 2026-12-08. Status: accepted 2026-12-08 with UX option C; phases 1-3 implemented by Claude 2026-12-09 (Codex was unreachable); phase 4 live check done 2026-12-09 (fixes: answered-call omissions rejected, adaptive crowd scale, recommended model when unset).

## Goal

Find the moments of a fight worth a highlight reel, judged on three kinds
of evidence together:

1. **What happens**: the scored strikes, takedowns and their density
   (fight_events), plus the frames themselves (a knockdown, a stagger, a
   fighter backing off).
2. **How the crowd reacts**: loudness rising above the fight's own
   baseline.
3. **How the commentators react**: their words and delivery (shouts,
   "oh!", "he's hurt", "huge shot", speech speeding up).

Then show those moments in Express › Footage › Fight metrics, so the
user can see them and turn them into picks in one step.

"Highlights" is taken (the Express Highlights tab, `AITask.highlights`),
and so is "strike highlight" (the limb overlay in StrikeHighlightRules).
This feature is **Fight Moments**: `AITask.fightMoments` with raw value
`fight_moments`, and table `fight_moments`.

## What exists

| Piece | Where |
| --- | --- |
| Scored actions | `fight_events` via `Database.fetchFightEvents`, shaped as rows by `MiniWizardFightRules.actions` |
| Grid | `Views/MiniFightPickView.swift` (`grid`, `gridRow`) |
| Crowd loudness | `Analyzer.cachedLoudnessCurve(url:)`: per-second RMS dB, cached by file fingerprint |
| Commentary | `Database.fetchTranscripts(videoID:)`: words with times (skip `isTranslation`) |
| Frames | `FightFrameSheets.frames(url:sheets:)` and `ThumbnailService.jpegFrames` |
| Job pattern | `startTechniqueAnalysis` in `App/AppStore+Technique.swift` |

Scenes already get a loudness boost (`scenes.excitement`) during
analysis. The fight grid never reads it, and it is per scene, not per
exchange.

## Pipeline

**Phase 1: candidates, local and free** (`Services/FightMoments/FightMomentSignals.swift`, a `nonisolated enum` with tests)

- Cluster fight_events into exchanges: gaps under 2.5 s join, and each
  exchange is padded by 1 s on each side, plus 3 s after its last action
  so the reaction is included.
- Score each exchange on four signals, each scaled 0 to 1:
  - **action**: count, significant strikes, takedowns, head shots,
    landed versus attempted.
  - **crowd**: peak minus the fight's median dB over the exchange plus
    4 s, the same scale as `Analyzer` (/12 dB). Also how long it stays
    loud.
  - **commentary**: exclamation tokens and a small hype lexicon
    ("oh", "wow", "hurt", "down", "dropped", "huge", "rocked",
    "big shot"). Also words per second against the fight's median, and
    repeated words ("oh oh oh").
  - **reaction lag**: crowd and commentary peaks 0 to 3 s after an
    action count, and peaks before it do not. This keeps a walkout
    cheer from scoring.
- Keep the top 12 candidates by combined score, at least 2 s apart.

**Phase 2: AI judge** (`AITask.fightMoments`, prompt in `FightMoments.prompt`, parsed by `FightMoments.parse`)

- One call, or a few in parallel, with about 6 frames per candidate from
  `FightFrameSheets`. Each candidate also sends its signal numbers and
  the commentary words in the window.
- The model returns, per candidate: a keep flag, a score from 0 to 10, a
  start and end it may tighten, a short title ("Ulberg drops
  Blachowicz"), a one-line reason naming the evidence, and the type:
  knockdown, flurry, takedown, near finish, reaction, or other.
- Moments with a score of 6 or more are kept and ranked 1 to N.
- **Without a provider** (offline, AI off), the Phase 1 ranking stands
  in. The UI says "Ranked from crowd and commentary only".

**Phase 3: store and job**

- Table `fight_moments`: `id, video_id, rank, start, end, score, kind,
  title, reason, signals_json, event_ids_json, provider, model,
  generation, created_at`. It is local only and not synced.
- Re-scoring a fight (a new fight_events generation) marks the old
  moments stale. The UI then offers "Find again".
- The job is `AppJobKind.fightMoments`: start, the status-bar row with a
  Stop button, and the result lands in the grid. No modal.

## UX: three options

**A. Stars in the grid (what was asked).** A leading ★N badge on every
row inside moment N. The first row of a moment carries its title in a
tooltip. Simple, but on 54 rows the stars are scattered, and you cannot
see a moment's start and end or why it was chosen.

**B. Moment bands in the grid.** The grid stays in time order. Each
moment's rows get one tinted band with a coloured bar down the left
side. The first row of the band is a header line:
`★ 2  Ulberg drops Blachowicz · 0:24–0:31 · 8.7`, followed by small
signal chips (🥊 action, 📣 crowd, 🎙 commentary, each filled by
strength) and an **Add Pick** button. Clicking the header selects every
action of the moment, and the preview on the right plays the window. A
toolbar toggle, **Moments only**, collapses the grid to the moment
headers.

**C. B plus a fight timeline strip (recommended).** Same as B, plus a
thin strip above the grid covering the whole video. It shows the crowd
loudness as a soft waveform, ticks for each scored action, and numbered
stars at the moments. Hovering a star shows its title and reason, and
clicking scrolls the grid to the band and selects it. You see at a
glance where the fight came alive and why the model picked it (for
example, a star sitting on a crowd peak). An **Add All Moments** button
next to Fight Story… makes one pick per moment, in rank order.

Common to all three:

- A **Find Moments** button in the Fight metrics toolbar, beside Fight
  Story…, with the SF Symbol `star.circle`.
- After a run, it changes to **Find Again**.
- Nothing is selected by default.
- A pick made from a moment carries the moment's title as its label
  (still fighter plus action words, per the Fight metrics rule).

## Phases

1. `FightMomentSignals` with tests: clustering, the crowd, commentary and
   lag signals, and the ranking.
2. `AITask.fightMoments` and its `AICatalog` entry, the prompt and the
   parser with tests, the table, and the job.
3. Grid UI for the chosen option, plus Find Moments and Add All Moments.
4. Live check on the Blachowicz–Ulberg clip. The moments should include
   the 0:18 exchange (two significant strikes) if the crowd and
   commentary agree.

Who implements: Codex from this plan; Claude builds, drives it live and
reviews.
