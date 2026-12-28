# Build releases on GitHub instead of this Mac

Date: December 28, 2026. Status: accepted by the user on December 28, 2026; phase 1 workflow written, not yet run.

Goal: a beta-to-stable release stops using about 535 MB of your connection. This Mac pushes the code; GitHub builds, signs, notarizes and publishes. Daily builds and tests stay here.

## What I checked (December 28, 2026)
- **It can work.** GitHub's `xcode-27` Macs have Xcode 27.3, the same build as yours (27C47).
- They run macOS 27.0.1 and yours is 27.3.1. That's fine for building, and another reason to keep tests here.
- The app also needs your private `VerticalCorn` package, so GitHub needs read-only access to that repository.
- The Google Drive settings file isn't in the repository either, and packaging stops without it.

## How a release would go
- **Beta:** you ask for one. Tests run here, I push, and a new `scripts/release-remote.sh` starts the GitHub job. You approve it on GitHub.
- **Stable:** the same, with the release name. GitHub compiles the stable app again, which should take 10 to 20 minutes.
- GitHub commits the new version number to `main`, so this Mac pulls afterwards (a few KB).
- `release.sh`, `bless.sh` and `make_pkg.sh` stay as they are. GitHub runs those same scripts, and releasing from this Mac still works as a fallback.

## Phase 1: Test build, nothing published
- Add `.github/workflows/release.yml`, started only by hand. This phase builds an unsigned beta, with no signing keys involved.
- It needs the `VerticalCorn` access; stand-in Drive settings are enough, so the real ones wait for phase 2. It proves the app compiles there and shows how long it takes.

## Phase 2: Signing
- A protected "release" environment: only `main` can use it, and every run waits for your approval.
- Keys go into a temporary keychain that is deleted after each run. Outside actions are pinned to exact versions, and nothing secret is printed, because this repository's logs are public.
- Test: build a signed, notarized beta without publishing it, and check its signature on GitHub.

## Phase 3: Real releases
- Turn on publishing, then make the next beta this way. You install it and check that it opens, updates and keeps its saved sign-ins. Then the next stable.

## What you'd do (I can't enter keys for you)
- Export the two Developer ID certificates with a password, and add them on GitHub as secrets.
- Add the two provisioning profiles, a notarization key from Apple, and the Google Drive settings.
- Approve a read-only key for `VerticalCorn`. I'll give exact steps for each.

## Risks
- **Your signing keys would be stored at GitHub.** Anyone who took over your GitHub account could sign apps as you, so two-factor sign-in is a must.
- GitHub lists 27.3 as a release candidate and can change its Macs at any time. The job stops with a clear message if 27.3 is missing.
- Standard GitHub Macs, `xcode-27` included, are free for public repositories (checked in GitHub's docs, December 28, 2026).

## Not included
- Daily builds, tests, and the download when you install an update on this Mac.
