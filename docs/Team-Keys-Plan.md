# Shared service keys and removing team members

Date: December 24, 2026. Status: implemented; the migrations
(`20261224120000_team_service_keys.sql`, `20261224160000_team_keys_locks.sql`)
are applied to the live project. `schema_version` stays 18.

Code: `Services/TeamKeys/ServiceKeys.swift` (which key a call uses),
`Services/TeamSync/SupabaseClient+Keys.swift`, `App/TeamSyncState+Keys.swift`,
`Views/Settings/TeamKeyRow.swift`, Members in `Views/TeamSettingsTab.swift`.
Every call to ElevenLabs or Sync Labs reads `ServiceKeys`, never the two
keychain types directly.

**Result:** the team owner saves each key once on a profile, and every teammate on that profile gets it automatically. The owner can also remove members.

## How it behaves
- Each key belongs to one team profile, so different brands can use different accounts.
- The profile uses its shared key first, then the Mac's own key if there is none. Profiles without a team work as they do today.
- Only the owner can share, replace or stop sharing a key. Members see "Shared by your team" and never the key itself.
- Nothing is uploaded until the owner clicks **Share with Team**. Existing keys stay private.
- "Part of the profile" means linked to it. The key is never written to the profile file, synced tables, logs or backups.

## 1. Server (one additive migration, `schema_version` stays 18)
- Store keys encrypted in Supabase Vault. A small private table links team, profile and service to each secret.
- Add functions to set, delete and fetch keys, and to check for changes. Setting and deleting need the owner; the rest need membership.
- Add `remove_team_member`, owner only. The owner can't remove themselves.
- Removing someone also cancels open invites sent to them or created by them, so they can't rejoin with one.

## 2. App: keys
- Save a fetched key in the Mac's Keychain under its team and profile, so it works offline.
- Fetch when a profile opens, after joining, and with each sync check. Replaced or deleted keys update the same way.
- Route all existing key readers (dubbing, voices, transcription, lip sync, language checks) through one lookup. A running job keeps the key of the profile it started on.
- Add the sharing controls to both key sections in Settings > AI. The missing-key warnings will recognise shared keys.

## 3. App: members
- Add **Remove…** beside each member in Settings > Team, visible to the owner, with a confirmation that lists the shared keys to replace.
- A removed person's Mac stops syncing and deletes its shared keys the next time it connects. Their local videos and projects stay.
- **Leave Team on This Mac** also deletes the shared keys, but still doesn't remove the person from the server.

## 4. Checks
- Test the migration on a local database first: owner, member, removed member, outsider and signed-out access.
- Add app tests for key order, profile switching, offline use, replacement and removal, then try it in a scratch copy of the app.
- Confirm that no key appears in the profile file, database or logs.
- Apply the migration to the live database last. Starting this plan approves that step; committing and releasing wait for your word.

## Good to know
- A member can still extract a key they can use. Use team keys with spending limits, and replace them after removing someone.
- Any member can invite people today, and whoever joins gets the keys. I'd keep that unless you want invites limited to the owner.
- Cloned ElevenLabs voices belong to one account, so share the key from the account that holds them.
- Teammates need the new app version. Older versions keep syncing but won't see shared keys.

## As built
- A removed account's profile is paused rather than detached, so signing in with the right address or being invited again resumes it.
- Signing out removes the shared keys from the Mac; signing in brings them back.
- A shared key that can't be read is an error, never a silent switch to the Mac's own key, which would bill another account.
