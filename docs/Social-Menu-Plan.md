# Social menu: platforms, their pages and one Social Report

Date: December 27, 2026. Status: phases 1 to 4 built, reviewed by Neon and tried with a real YouTube account (December 28, 2026). The combined total is in by the user's decision; it leaves out numbers that end more than a week before the period does, or that cover another window.

Goal: replace the "Instagram" group in the sidebar with "Social". It holds a Social Report, then each connected platform with Posts, Reports and Schedule under it.

## The menu
- **Social** → Social Report; **Instagram** → Posts, Reports, Schedule; **YouTube** → Posts, Reports, Schedule. TikTok joins the same way when it is built.
- A platform is listed when the open profile is connected to it in Settings. An expired sign-in keeps it listed, with a Reconnect message on its pages.
- Instagram connections are shared by all profiles today. Settings → Social gets a "Use in this profile" switch per connected account, on for the ones each profile already uses. Switching it off only hides the account there, for posting and reports too; nothing stored is deleted.
- Instagram is also listed when the profile only follows public accounts, with Posts and Reports; Schedule joins once an account is connected. Settings → Social gets "Follow a public account…", so a new profile can start without connecting.
- One more exception: a platform stays listed while any profile still has posts waiting on it, because Schedule covers every profile and you must be able to reach them.
- While Instagram or YouTube is not connected, a last row, "Add Platform…", opens Settings → Social.
- Platforms fold open and closed, and the app remembers it. The View menu lists the same pages with full names ("YouTube Posts"). ⌘7 and ⌘8 open Instagram Posts and Reports, and do nothing while Instagram isn't listed.

## Phase 1: Menu and Schedule
- One `SocialPlatforms` rule decides what is listed. Nothing is hidden or redirected until the profile, its sign-ins and the queue have loaded. The YouTube sign-in is checked after launch, on profile switch, after a sign-in failure and when the Google app settings change.
- Instagram gets a real "sign in again" state (expired, missing or refused token) with a Reconnect message. It has none today. YouTube's is remembered after a restart, which it isn't today.
- Schedule is filtered to one platform and still covers every profile. Export badges and notifications open the right one. The status bar shows one "needs you" button per platform.
- If the page you are on stops being listed, you land on Sources. An old saved Schedule opens the first listed platform's Schedule. Each phase adds only rows whose pages exist.
- **Fixes to scheduling as built:** a profile with open posts can't be deleted until they are done or cancelled, and deleting it removes its YouTube sign-in. If YouTube is disconnected before a video goes public, the post asks you what happened instead of checking forever.

## Phase 2: YouTube Posts
- A grid of the channel's videos: thumbnail, title, date, visibility (public, unlisted, private, scheduled), views, likes and comments, with sorting, Refresh and Open on YouTube. Each refresh costs a few of the 10,000 daily request units.
- All YouTube data, thumbnails included, is kept on this Mac for at most 30 days and erased on disconnect, on revoked access and with the profile; a refresh still running is stopped first. It never goes to Team Sync or AI, so no Ask AI on YouTube pages or the Social Report.
- Learning your taste and making templates stay Instagram-only.

## Phase 3: YouTube Reports
- Views, watch time, average view duration, likes, comments, shares, subscribers gained and lost, daily charts and top videos.
- Uses the YouTube Analytics API, which must be switched on in your Google Cloud project. First step: one test call, because Google's page contradicts itself on which permission it needs.
- If it needs another permission, it is optional: posting keeps working without it, and Reports asks you to allow it. The permission is then also added to the Google app's consent screen, and people still see Google's "unverified app" warning until Google verifies it.
- YouTube's days are Pacific time and run a few days behind, so pages show the dates really covered. "All Time" starts when the channel was created.

## Phase 4: Social Report
- **Combined totals on top:** views, likes, comments and shares added up across accounts, labelled as Clip Builder's own sum, with a note that platforms count differently. A total says which accounts it includes when one is missing. The user chose this on December 27, 2026, knowing YouTube's API terms forbid it; it stays in one small, separate piece so it can be removed. Below it, labelled columns side by side, one per connected account, each naming its source.
- Each column has views, likes, comments, shares and followers or subscribers for one period, with a daily views chart. Each states the dates it really covers, because Instagram's daily history is shorter than YouTube's. Where Instagram only has a total for the window, the column shows it without a chart. Missing numbers show as "–", never 0.
- **Same reel, both places:** reels posted from Clip Builder to both platforms, with each one's numbers to date next to each other. A small table in the profile's library remembers every post, because YouTube posts aren't kept there today. It fills in from posts already recorded and is not synced.
- Coming up: this profile's next posts on all platforms, and how many were sent. Those counts can be added up, because they are our own data.
- If one platform fails or is offline, only its column says so.

## Checks
- Tests: what is listed in each state, profile switches, old saved sections, Schedule filtering and links, missing values, the 30-day limit, erasing during a refresh, posting without the reports permission.
- Then a live run in a scratch copy with your channel, reading only; nothing gets posted.
- Before you connect YouTube Reports for real use: update the site's privacy page, link it and YouTube's terms in Settings → Social, and follow YouTube's logo rules. I ask before pushing the site, because it goes live at once, and before asking Google to verify the app, which needs that page first.

## Decided
- Instagram stays visible for profiles that only follow public accounts (December 27, 2026).
- The Social Report shows combined totals (December 27, 2026).
