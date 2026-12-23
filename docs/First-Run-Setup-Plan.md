# First-run setup

December 23, 2026. Status: implemented, uncommitted, not released.

**Today:** a new install opens on an empty Sources page. That the AI features need a signed-in tool shows only as an 8-pixel dot in the status bar, and the brand kit sits in Settings › Profile. The only checklist is in Resources › AI Lessons, and it covers what the AI learns, not what the app needs.

**Goal:** one short page that says what is ready and fixes what is not.

## What it does
- **AI tools:** the tools found on this Mac, each with its state and a Sign In button; links to get one when there is none. One signed-in tool is enough.
- **Brand kit:** brand name, logo and accent color, written to the profile as you type. Done once there is a logo, an accent color, or a brand name other than the profile's own name.
- **First video:** goes to Sources. Done once the profile has a video.

## Rules
- Opens by itself once, only on a new install: no videos, no project but Home, not in a team, never shown before on this Mac. Nobody who already works in the app sees it unasked.
- Always there: Help › Set Up Clip Builder, and the empty Sources page.
- Nothing is required: Done closes it whatever is left.
- Signing in happens in the sheets the app already has; setup steps aside for them and comes back.

## Where
- `Services/FirstRunSetup.swift`: the rules (tested). `Views/SetupSheet.swift`: the page and how it opens.
