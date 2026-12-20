# Team Join Plan

2026-12-18. Status: implemented (uncommitted); Neon review passed after 14 rounds (round 14: NO ISSUES); live join tested end to end on a scratch app. Server migrations 20261219000000–050000 are live (schema_version stays 18); the send-team-invite edge function is written but not deployed (needs SMTP secrets); the join page needs GitHub Pages enabled (source: Actions) and a push. Destinations always offer every choice that applies (no collapse when Default is empty).

Sources: tester reports aaf2c767 (rejected sign-in code) and 35719ccd
("Missing recipes"); Neon's audit (build-debug/review/team-join-ux/neon-plan.md),
whose claims below were checked against the code. The user decided on
2026-12-18: invites go out **by email with a link**, an invite works **only
for the invited email**, and on joining the app **asks each time** whether to
open the team as a new profile or merge it into the open one.

## Job and outcome

A teammate who was invited goes from "a teammate wants me in" to "the team's
profile and recipes are on my Mac and syncing" without knowing what an
invite code, a shared profile or attaching is. Success: one click in an
email, one 8-digit code, one choice about their own profile, and a status bar
row that says the team is syncing. Mode: Operate (native macOS sheet, system
controls, DESIGN.md tokens).

## What goes wrong today (verified)

- Nothing tells the teammate which email to use. Any address gets a code
  and an empty account (`create_user: true`, SupabaseClient.swift:37). This
  is what happened to the tester.
- The invite is a 36-character UUID the owner copies by hand. No email is
  sent, pending invites can't be listed or revoked, and the server can't
  look up an invite for the address you signed in with (RLS `invite_access`
  needs membership, foundations.sql:91).
- Every invite failure says "HTTP 400". `redeem_invite` raises one exception
  for missing, expired, used and wrong-email (phase1.sql:607-613).
- After Join Team nothing happens: no message, no next step
  (TeamSyncState.swift:214-221). The teammate still has to find the Shared
  profile picker and Attach This Profile…
- Create Team sits above Join Team even when you already belong to a team
  (TeamSettingsTab.swift:36-45). Neither a duplicate team nor a wrong attach
  can be undone: there's no delete-team, leave or detach control, and
  `bindSync` refuses a second scope (Database+BrandSync.swift:177).
- **Attaching is not a merge for the profile.** On a join, the team's
  profile document replaces the local one whole, recipes included
  (TeamProfileDocument.swift:~126; the local-recipe merge at ~118 and
  AppStore+Recipes.swift:53 is never reached on a join). Unmatched local
  videos, projects and people are uploaded to the team. The attach sheet
  says "Matching records merge" and lists 56 tables, 9 under raw SQL names.
- Outside Settings the only sign is an icon-only title-bar button and a
  status bar row that says "Team sync" (QATitlebarAccessory.swift:~77,
  TeamSyncState.swift:110).
- Smaller defects: `signOut` keeps the previous account's team selection
  (TeamSyncState.swift:514-527); an expired refresh token shows "HTTP 400"
  and stays stored instead of asking to sign in again
  (TeamSyncSession.swift:76-89); an attached profile whose first sync never
  finished shows an endless "Loading recipes…" in Nano step 2.

## The flow

**Any member.** Settings › Team › Members › Invite: type the email, press Send
Invite. The server creates the invite and emails it. The row then shows
under Pending invites with Copy Link, Resend and Revoke. If the email fails,
the row says so and Copy Link is the fallback.

**Email.** Subject "Join Peace Grappler in Clip Builder". One button, "Join
in Clip Builder". Under it the invited address, the expiry (7 days), and a
download link for anyone without the app.

**Teammate.** The button opens the app on a **Join a Team** sheet:

1. *You're invited to Peace Grappler.* The invited email is shown and
   locked. A "Not you?" link explains that the invite works only for this
   address. One button: Send Code.
2. *Enter the 8-digit code we sent to ms@….* The code field gets focus,
   and Return verifies. A 60-second resend timer. Errors appear beside the
   field in red, not at the top of the form.
3. Verifying redeems the invite automatically; there is no separate Join
   step.
4. *Where should Peace Grappler go on this Mac?* This is the ask-each-time
   choice, as two radio rows with real counts:
   - **New profile "Peace Grappler"** (selected by default): "Default and
     its 2 recipes stay as they are. Peace Grappler's 12 recipes and shared
     library download into a new profile."
   - **Merge into Default**: "Peace Grappler's settings and 12 recipes
     replace Default's 2 recipes and settings. Default's videos, projects
     and people are shared with the team." Then "Show what's shared (N)",
     listing only the tables with rows, all with readable names.
   If Default is empty, the choice collapses to one button. If Default is
   already attached elsewhere, only New profile is offered. If another
   local profile is already attached to this team profile, the action is
   "Switch to it".
5. **Join and Sync** closes the sheet. The sync runs as an AppJobs row with
   Stop, and ends with a notice: "Peace Grappler is ready: 12 recipes".

**Without the link** (Mac 2, a lost email): the same sheet opens from the
title bar. After sign-in it lists invites waiting for this address, each
with a one-click Join; no code to paste. If there are no teams and no
invites: "ms@… isn't on a team and has no invites. Use a different email,
or ask a teammate to invite this address." Create a Team is a
secondary link, never the first control.

**Seen everywhere when not on a team:**
- The title bar shows a labelled **Join Team** button (`lineLimit(1)`,
  `fixedSize`), and **Sign In** when attached but signed out.
- The status bar says "Not on a team", "Team: signed out" or "Team: first
  sync not finished", and clicking it opens the sheet.
- Nano step 2 and Recipes show, when unattached, a quiet line: "Looking for
  your team's recipes? Join Team…". It sits beside the "N more recipes are
  for other video types" line that shipped in 16956a3.
- The endless spinner becomes a message with Sync Now.

**Recovery:** Settings › Team gets **Leave Team on This Mac…**, which wraps
`detachSync`, keeps the local data, and leaves the team's copies untouched.

## Server (schema_version stays 18; no synced table changes)

- `preview_invite(code)`: anon-callable. Returns team name, the invited
  email masked, and status (valid, expired, used, revoked). Used rows are
  kept with `redeemed_at` set, so "used" can be told apart from "typo".
- `redeem_invite_v2(code)`: returns a status instead of raising: joined,
  already_member, wrong_email, expired, used or revoked. The old
  `redeem_invite` stays for 1.163-1.181 clients.
- `my_pending_invites()`: invites for the signed-in user's confirmed email.
- `team_pending_invites(team)` and `revoke_invite(id)`, for members.
- `team_invites` gains `redeemed_at`, `revoked_at` and `email_sent_at`
  (additive).
- Edge Function `send-team-invite`: checks the caller's JWT, calls
  `create_invite` as the caller, and sends the email through the existing
  Gmail SMTP (a 500-a-day cap, fine for a team of a few). Not
  `auth.admin.inviteUserByEmail`, which refuses addresses that already
  exist.

## The link

Gmail's web client and some chat apps drop or refuse to link custom
schemes, so the email can't link to `clipbuilder://` directly. The email
links to a static HTTPS page `…/join#code=…&email=…`. The fragment never
reaches a server log. The page has an "Open in Clip Builder" button that
goes to `clipbuilder://join?code=…&email=…` (`clipbuilder-beta://` for Beta
testers), a Download button, and the code as copyable text.

Supabase serves edge-function HTML as plain text on its own domain, so the
page needs real hosting. GitHub Pages on the repo needs no new domain, no
entitlement and no provisioning change. Universal Links are out of scope.

The app registers the schemes in `Configuration/GoogleDrive-Info.plist` from
a build setting: `clipbuilder` in GoogleDrive.xcconfig, `clipbuilder-beta`
in Beta.xcconfig. The untracked `GoogleDrive-Local.plist` needs the same
entry, or local-plist builds lose it. make_pkg.sh is unchanged.

There is no URL handling in the app today. Add it once, in
`TerminationDelegate.application(_:open:)`, so a cold launch keeps the
invite until the window is up. Ignore it in the test host.

## Phases (each ships on its own)

1. **Join sheet and honest attach, client only.** New `TeamJoinSheet`, plus
   pure `TeamOnboarding` (invite parsing, destination options, unique
   profile name) with tests. Create-new-profile-then-attach. Readable names
   for the 9 tables, and only non-empty tables listed. Join leads straight
   to the profile choice. Create Team moves below Join. Fixes for signOut,
   expired refresh token, 429 ("wait a minute"), the endless spinner, and
   the "Invalid sync response: invite code" wording. Leave Team on This Mac.
   Files: TeamSyncState, TeamSyncSession, SupabaseClient(+Team),
   SyncMapping, SyncTable, TeamSettingsTab, ContentView, NanoRecipeStep,
   AppStore(+Projects).
2. **Server invites.** The migration above, plus pending invites in
   Members, one-click Join for invites waiting for your address, and the
   specific messages. A 404 fallback for unmigrated servers.
3. **Email and link.** The Edge Function, the GitHub Pages join page, the
   URL schemes and handler, and Send Invite / Resend / Copy Link.
4. **Visible state.** The title-bar Join Team / Sign In label, status bar
   text, and the Recipes and Nano hint. Can go before 2 or 3.

Phase 1 alone would have saved the tester: the sheet tells them to use the
invited address, and joining ends at the profile choice instead of an empty
form.

## Decisions (user, 2026-12-18)

- Any team member can invite and revoke, as the server allows today. The
  app's copy says "a teammate", never "the owner".
- Merge into an existing profile keeps today's behaviour: the team's profile
  document, recipes included, replaces the local one. TeamProfileDocument is
  not changed; the sheet states the replacement plainly, and New profile is
  the default.
- The join page is hosted on GitHub Pages for this repo.
- Someone who never uses a team can hide the prompts. "Don't show again"
  on the title-bar Join Team button and the Recipes/Nano hint stores a
  per-app flag. The status bar row stays (it's quiet) and Settings › Team
  is always reachable.
