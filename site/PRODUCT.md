# Product

<!-- impeccable:product-schema 1 -->

Scope: the Snapwell **marketing site** (`site/`, snapwell.co). The macOS and iOS
apps live in the same repository but are a separate design surface with their
own native design language. Except for Positioning and Words and voice, this
record governs the website only.

## Platform

web

## Stack

Next.js (App Router, Turbopack) + Tailwind v4, deployed as the snapwell.co
marketing site. Fonts via `next/font/google`. Vercel Analytics and an Intercom
widget are already wired in. This is an existing codebase, not a stack choice.

## Users

Primary visitor: **designers and creative professionals** — UI, product, brand,
and motion designers — who build reference libraries. They save screenshots of
interfaces, posters, type specimens, interiors, and video stills, and they
accumulate thousands of them. Their real scene is a full Screenshots folder and
a Figma/Notion/Are.na patchwork where nothing is findable six months later.
They are on macOS, they have strong taste, and they read a landing page's craft
as a proxy for the app's craft.

Secondary, confirmed by product content but not the conversion target: home
renovators organizing project inspiration, and general creative collectors.

## Product Purpose

Snapwell is an inspiration library for Mac, iPhone and iPad. You save images
and videos; AI describes and tags each one in the background; you find things
later by what's in the picture rather than by remembering a filename or
maintaining folders. Success is a visitor understanding, in seconds, that the
organizing happens *for* them, and then downloading the app.

## Positioning

This section and "Words and voice" apply to everything that describes Snapwell:
the site, README, App Store text, Help Center, extension listing and the apps.

**Free, no account, open source, and a native app on Mac, iPhone and iPad.**
That combination sets Snapwell apart, together with a library kept as ordinary
files in the user's own storage. Automatic organizing leads the page, but it
isn't unique.

- **Eagle** is a paid desktop app that also keeps files locally, and offers AI
  search, color search and MCP. Never call it a cloud service, and never claim
  those features are only in Snapwell.
- **mymind, Are.na, Pinterest and Milanote** are online services that need an
  account.
- **Photos or a Screenshots folder** costs nothing, but mixes references with
  personal photos and doesn't describe them for search.

Not for: teams that need a shared library, Windows or Android users, or people
who want to discover new images rather than keep their own.

## Words and voice

- Speak to designers first. Use design examples, such as App design or Posters,
  before home projects.
- The promise is "Everything you save, organized automatically." Say close by that
  this means AI describes and tags each item. Never suggest that Snapwell sorts
  items into Spaces by itself.
- Plain, short and honest. Name the feature, then say what it does.
- Use: inspiration, library, save, find, what's in the picture, moodboard.
- Avoid: AI-powered, second brain, asset management, workflow, seamless.
- Explain on first use: Space (a collection) and MCP (how AI apps connect).
- The worries to answer: setting up AI (Apple Intelligence needs no key on
  supported devices), and who sees the images (Snapwell has no server).

## Operating Context

- Capture happens constantly and carelessly: `Cmd+Shift+4`, share-sheet from
  Safari/Instagram/X, AirDrop, drag from Figma. Filing never happens.
- Retrieval happens under pressure, months later, with only a visual memory
  ("that login screen with the gradient card").
- The library is cross-device: collected on iPhone, worked with on Mac, synced
  over the user's own iCloud.
- On eligible devices running OS 27 or later, new configurations use Apple
  Intelligence on-device without an API key. Users can instead bring a key for
  OpenAI, Anthropic, Google Gemini, or OpenRouter, or use Ollama on Mac.

## Capabilities and Constraints

- Import images and videos: drag, paste, web images, iOS Share Extension,
  drop folder (`queue/`) watched by the Mac app.
- Automatic AI analysis per item with Apple Intelligence, a selected cloud
  provider, or Ollama on Mac, plus per-Space custom guidance prompts.
- Device-local grid controls choose 1–4 columns on iPhone, 1–8 on iPad, and
  2–8 on Mac; library shuffle randomizes All Media and Space browsing.
- Content-based search across AI-detected descriptions.
- Spaces: collections with drag-and-drop. There is no export of a whole Space.
- Built-in MCP server on Mac, off by default: the Claude and ChatGPT desktop apps
  and other local MCP clients can search, view, add to and organize the library,
  but not delete images or videos. Not available to Claude on the web or mobile.
- iCloud sync between Mac and iOS; storage is a plain folder in
  `~/Documents/Snapwell/` with sidecar JSON — inspectable, not a black box.
- Free, open source (GitHub), distributed on the App Store for Mac and iOS.
- No subscription, no account, no analytics/telemetry in the apps.
- Requires macOS 15+ / iOS 17+. The iOS target is
  `TARGETED_DEVICE_FAMILY = "1,2"` — iPhone **and** iPad (verified in
  `ios/Snapwell.xcodeproj/project.pbxproj`).
- A silent 12.5s screen recording of the Mac app exists at
  `site/public/video.mp4` (2518×1484, no audio track). It demonstrates the
  library grid and a live search. This is the strongest proof asset the site
  has; the Mac and iOS stories are told as separate beats.

## Brand Commitments

- Name: **Snapwell**. Domain: snapwell.co. App icon exists at
  `site/public/icon.png`.
- Two CTAs, both real: App Store listing and the GitHub repository.
- Voice: plain, unhyped, technically honest. Never salesy.
- **Binding constraint from the user:** the real Mac and iPhone app screenshots
  (`site/public/hero/mac.webp`, `iphone.webp`) must survive any redesign. They
  are the product's strongest asset.
- **Binding negative constraint:** the page must not read as "another
  AI-startup landing page." An outcome that is polished but generic is a
  failure, not a partial success.
- **Standing visual preference (chosen 2026-08-05):** the user deliberately
  took the category standard — the conventional native-Mac-app landing page —
  over an invented visual world. Conventions are to be embraced at full
  fidelity, without irony or smuggled quirk. Craft bar: **Raycast**. Ground is
  **dark** (near-black); the previous gold accent is retired in favour of a
  neutral/cool one. Future work on this surface inherits this commitment
  rather than re-opening it.

## Evidence on Hand

- Real app screenshots: `site/public/hero/mac.webp` (2556×1700, the Mac library
  grid with search field), `site/public/hero/iphone.webp` (963×1701),
  `site/public/hero/background.webp`, `site/public/preview.webp`.
- The Mac screenshot's own content is unusually good raw material: Nike
  typographic posters, UI captures, terminal windows, interiors, video stills,
  AI-generated tag chips ("Typography Posters", "Rounded Cards", "Brand
  Advertising", "Workflow Connector", "Action Buttons") visible on an item.
- Real feature list and privacy statement in the repo root `README.md` and
  `PRIVACY.md`.
- **Absences that must not be fabricated:** no user counts, no testimonials, no
  press, no review quotes, no benchmarks, no pricing tiers, no roadmap dates.
  The product is free; there is nothing to price.

## Product Principles

1. **The collection is the hero.** The product's own material — real images,
   real tags, real search — is more persuasive than any illustration of it.
2. **Show the mechanism, don't assert it.** "AI tags everything" is a claim;
   the tag chips appearing on a real screenshot is proof.
3. **Ownership is the difference.** Free, no account, open source, and files in
   the user's own storage — stated as fact, never as fear-marketing.
4. **Craft is the pitch.** The audience is designers; the surface's own
   execution is read as evidence about the app.
5. **Nothing invented.** No fake social proof, no invented numbers. The page
   ships only what is true.

## Accessibility & Inclusion

No product-specific standard established beyond the baseline: the current site
respects `prefers-reduced-motion`, and any replacement must keep doing so.
