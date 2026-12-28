# Scheduled posting to Instagram, YouTube and TikTok

Date: December 27, 2026. Status: phases 1 to 3 implemented, YouTube tested for real, private and public; no real Instagram post yet; phase 4 not started.

Changes made while implementing:
- Posting does not run through `AppJobs`: switching profiles cancels every job there. `PublishScheduler` owns the work and has its own status bar row with Stop, as Drive transfers do.
- YouTube videos upload private as soon as they are scheduled, then get their publishing time as a separate, repeatable step. A lost answer is therefore retried by itself, on the same video.
- One caption serves both platforms: it is YouTube's description, beside a title of its own. YouTube picks the cover.
- Settings has a Publishing tab. YouTube uses the same Google app as Drive, with its own sign-in for each profile.
- Drive no longer forces a new sign-in after seven days; Google's refusal does. The Google app is in production since December 27, 2026.
- Only the app holding `publish_queue.lock` posts, so two copies on one data folder cannot both post. A queue found in another folder or on another Mac holds its posts until the user confirms them.

Goal: pick a finished reel, the accounts, a caption for each and a time; the app posts it. You approve each post when you schedule it.

## What each platform allows
- **Instagram:** fully automatic. It has no scheduling of its own, so our app must be running at that time.
- **YouTube:** fully automatic, even with the Mac off. We upload early as private and YouTube publishes at the set time (`publishAt`).
- **TikTok:** not fully automatic. Its guidelines reject tools that post to accounts you or your team manage, and unapproved apps can only post privately. We send a draft to the TikTok inbox and you tap Post. Limit: 5 unposted drafts per 24 hours.
- I read TikTok's rules through search summaries, because its site is blocked on this network. Confirm them before Phase 4.

## Phase 1: Queue and scheduler, Instagram only
- New `PublishQueue` database, separate from the profile databases, so posts go out whichever profile is open. Stable and beta each keep their own queue, so a post can't go out twice.
- Scheduling saves a copy of the video, caption, cover and account. Later edits or deletions don't change a scheduled post.
- New `PublishScheduler`: checks at launch, on wake and at the next due time. Posting runs through `AppJobs`, with Stop.
- States: scheduled, uploading, posted, needs attention, cancelled. Each step is saved, so a restart picks up where it stopped.
- Failed uploads retry up to 3 times. If the connection drops during the final publish call, never retry blindly: check the account's recent reels, then ask you.
- Up to 2 hours late (Mac asleep, app closed): post on return. Later than that: ask first.
- Settings: Open at Login, and keep the Mac awake while uploading. Notifications for posted, failed and missed.
- The release-quality check runs when you schedule, along with length, file size, caption limits and token expiry.

## Phase 2: Schedule sheet and calendar
- The Publish sheet becomes "Post Now or Schedule", with a tick, account and caption per platform. It suggests your best Instagram times.
- New Schedule page in the sidebar: a week view and a list, with Edit, Reschedule, Post Now and Cancel. Exports cards show a "Scheduled" badge.

## Phase 3: YouTube
- Separate Google sign-in from Drive, reusing its sign-in code; tokens in the Keychain. It needs a scope that can edit videos, so Reschedule and Cancel work.
- Title (100 characters), description, made-for-kids and altered-content choices. Cancel leaves the video private on YouTube.
- Set the Google app to "In production"; in "Testing", sign-in expires every 7 days. First step: one private test upload, then a scheduled one.

## Phase 4: TikTok drafts
- Register a TikTok developer app and connect the account. At the set time, upload the draft and notify you, with the caption ready to copy.

## Checks
- Unit tests with a fake clock and fake network: due, late, restart mid-upload, unclear publish result, time zone and daylight saving changes, two app copies.
- Live tests use a test account or private posts, and I ask before each one that would be public.

## Decisions for you
- Is it fine that Instagram needs the Mac awake and the app open? A server could remove that, but it would hold your Instagram token and video. I'd start without it.
- Is a TikTok draft enough? The alternative is a paid, TikTok-approved posting service with access to your account. I'd start with drafts.
- Left out: auto-replies, choosing what to post for you, and sharing the queue with your team.
