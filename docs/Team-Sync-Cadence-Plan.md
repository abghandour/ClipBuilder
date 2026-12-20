# Team Sync Cadence Plan: send by itself, pull on one click

2026-12-20. Status: accepted by the user 2026-12-20 (send automatically: yes;
both settings default on; 45 s send delay and 3 min check). Phases 1–4
implemented the same day, uncommitted, compile only (no live drive, suites not
run). The phase 2 migration is written but NOT applied: `supabase db push`
cannot reach the Postgres pooler through this network; until it is applied the
check finds no RPC (404) and stays silent, sending works without it. Changes
the October 17, 2026 manual-only decision for sending only:
`TeamSyncSchedule.fullCyclesManualOnly` pins that full cycles still never start
by themselves.

Companion change, already made (uncommitted, 2026-12-20): a quieter sync log.
Each cycle ends with one line ("Sent 3 changes · received footage and picks",
`TeamSyncSummary`), per-table "Syncing …" steps update only the job row, a
cycle that moved nothing writes no App Log line (except with Verbose on), and the
status chip shows a progress ring while syncing and the last result in its tooltip.

## Why

Manual-only sync keeps undo safe, but it means:

- your own work sits in the outbox until you remember Sync Now, so a
  teammate opening the same profile sees stale footage and picks;
- you cannot tell whether teammates changed anything without running a full
  ~56-table cycle.

Fully automatic pulls are the wrong fix. When a teammate's picks or scenes
arrive, `performCycle` calls `store.forgetAllMiniUndo()`
(`App/TeamSyncState.swift`), so a timed pull in the middle of editing would
wipe undo history without warning. The October decision was right about that.

## The design

Split sending from receiving.

1. **Send by itself.** Local edits upload about 45 s after the last change,
   while the app is running and online. Push-only cycles never apply remote
   rows, so undo is never touched.
2. **Check, don't pull.** Every 3 minutes while the window is active (never in
   the background, never when offline or paused) and on app activation, ask the
   server how many rows teammates changed since the last pull. The answer goes
   on the status chip: "Synced" becomes "4 new from team".
3. **Pull on one click.** Clicking the chip (or Sync Now) runs today's full
   cycle. That is the only moment remote rows arrive and undo can be cleared,
   and the user chooses it.

Stays the same: Sync Now, the titlebar sync button, attach/join syncs, the
post-analysis and recipe-dub `requestSync()` calls (those become full cycles as
today), the AppJobs row with Stop, the offline label.

## Phases

Implementation map: `SyncEngine.pushOnly` / `teamChangesWaiting`,
`SupabaseClient+Cadence.swift`, `Database+SyncSent.swift`,
`TeamSyncCadence.swift` (rules, tested in `TeamSyncScheduleTests.swift`),
`TeamSyncState+Cadence.swift` (scheduler), the chip in `AppStatusBar`, the two
toggles in `TeamSettingsTab`, migration `20261220000000_team_changes_since.sql`.

### Phase 1: push-only cycle in the engine

- `SyncEngine.push(log:)`: the gate (`admitSync`), `bindSync`, then for each
  table only the push loop (`pendingSyncChanges` → `client.push` →
  `acknowledgeSyncChanges`). No pulls, no `applySyncRows`, no
  `beginSyncProfileAdoption`.
- Conflict rule (as built): the server keeps the last write with no stale
  check (`stamp_sync_row` only stamps). So before each batch the push asks for
  the server stamps of those rows written after this Mac's pull cursor
  (`SupabaseClient.stampsSince`). Any stamp that is not one this Mac's own
  automatic send recorded (`sync_sent_stamps`, filled from
  `pushReturningStamps`, cleared after every full cycle) means a teammate, or
  this account on another Mac, wrote it: the push stops (`.teamChanged`), the
  chip shows "N new from team", and sending holds until a full cycle merges.
  A small window between the check and the push remains, as in the full cycle.
- `profile_documents` is excluded from push-only: it is three-way merged on
  pull (`TeamProfileDocument.mergedDocument`), so it only travels in a full cycle.
- Tests: push-only leaves cursors, `changedTables` and adoption state untouched.

### Phase 2: the "new from team" check

- Server: one RPC, `team_changes_since(team_id uuid, profile_id uuid,
  since timestamptz) returns int`, `SECURITY INVOKER`, member-only through the
  existing RLS. It counts rows across the synced tables with
  `server_updated_at > since AND updated_by <> auth.uid()` (every synced table
  has `updated_by`). A migration under `supabase/migrations/`, applied with the
  Management API when `db push` times out, logged in `schema_migrations`. It
  does not raise `schema_version`. Released builds never call it, so it needs no gate.
- Client: `since` is the oldest local pull cursor's timestamp (stored per
  table today). One request, a few ms; no rows are transferred.
- `TeamSyncState.teamChangesWaiting: Int?`; the chip shows "N new from team"
  when it is above zero. A failed check changes nothing visible (offline already
  has its own label).
- Tests: the RPC's SQL against a fixture (own rows excluded, other profile's
  rows excluded); the chip text from `TeamSyncSchedule`.

### Phase 3: the scheduler

- Replace `TeamSyncSchedule.manualOnly` with `TeamSyncSchedule.cadence`
  constants (push debounce 45 s, check interval 180 s) and update
  `TeamSyncScheduleTests` to pin the new rules: no full cycle ever starts from
  a timer, launch, resume or network return; only pushes and checks do.
- Push trigger: the outbox count rising (`syncPendingCount`) restarts a 45 s
  debounce; a running cycle defers it (`syncRequested` pattern).
- Check trigger: app activation plus a 180 s timer while active; skipped while
  a cycle runs, while paused, offline, or signed out.
- Pushes and checks do not open an AppJobs row (they are seconds long and
  quiet); a push failure shows on the chip ("Couldn't send, retrying") and goes
  to the Errors log once, not once per retry.

### Phase 4: settings and the log

- Settings > Team: "Send my changes automatically" (default on) and "Check for
  teammates' changes" (default on). Off for both restores today's manual-only
  behavior exactly.
- Log: an automatic push writes one line only when it sent something ("Sent 2
  changes"); checks write nothing; Verbose shows both.

## Decisions for the user

1. Accept reversing manual-only for **sending** (receiving stays one click)?
2. Defaults: on for both toggles, or off (opt-in)?
3. Debounce 45 s and check every 3 min, or other numbers?

## Risks

- Push-only cycles must never push over a teammate's newer row. Phase 1 has to
  confirm the server-side rule before it ships; if the server is last-write-wins
  with no stale check, push-only must first pull just the rows it is about to
  push (by sync_id), which makes it cheaper than a full cycle but not free.
- Released builds (1.181 and older) are unaffected: they only sync manually and
  ignore the new RPC.
