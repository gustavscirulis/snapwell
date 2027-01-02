# Architecture and platform conventions

## Shared file storage

All apps read/write the same structure, in `Documents/` of the iCloud container `iCloud.co.SnapWell` (the
Snapwell folder in iCloud Drive). Without iCloud, the Mac uses `Snapwell/` in its sandboxed Application Support
(`LibraryLocation`) and iOS uses its local storage.

```
Documents/
├── images/     (media files: {id}.png, {id}.mp4, etc.)
├── metadata/   (sidecar JSON: {id}.json — same ID as media)
├── thumbnails/ (generated: {id}.jpg)
├── spaces.json (space definitions + guidance config)
├── canvas/     (canvas layouts: {spaceId}.json)
├── comments/   (comments on images: {itemId}_{commentId}.json)
├── .trash/     (auto-emptied after 30 days)
└── queue/      (drop folder, imported by the Mac app)
```

## iOS app

Syncs media and spaces via iCloud. Can run AI analysis and write results back to sidecars. The only external dependency is [DialKit](https://github.com/mikelikesdesign/dialkit-ios) (pinned to 0.3.0), a **DEBUG-only** dev tool — every reference lives inside `#if DEBUG`, isolated to `Views/Debug/DebugDialOverlay.swift`. Its floating panel triggers the nudge sheets on demand and tunes their layout live; Release builds reference no DialKit symbols.

Note the iOS project does **not** use XcodeGen — `ios/Snapwell.xcodeproj/project.pbxproj` is hand-maintained, so a new Swift file needs a `PBXFileReference`, a `PBXBuildFile`, a group `children` entry, and a `Sources` build-phase entry. Files added inside `Assets.xcassets` need no pbxproj edit.

**iCloud handling is critical** — files may exist as `.icloud` placeholders. All loading code must detect placeholders, trigger downloads with `startDownloadingUbiquitousItem()`, and wait for completion.

**Library refresh** reads iOS media sidecars in bounded background batches and applies changes on the model context's actor. Both apps resolve memberships from a Space lookup for the sync pass. If the Space store cannot be read, defer media reconciliation until it is available. `Shared/SearchIndexService.swift` compares content hashes, so a rebuild only processes new, changed and removed items. Analysis and backfill update the index directly.

**iOS preview cache** uses the full source URL and target width for disk keys. Fullscreen originals bypass the JPEG disk cache to preserve quality and transparency.

**Folder access** uses security-scoped URL bookmarks via `FileSystemManager`. User picks the Snapwell folder once on first launch.

**FullScreenImageOverlay gestures** use a mode-locking pattern (dismiss/scroll/swipe/zoom lock on first touch). Respect this when modifying gesture code.

Bundle ID: `co.snapwell`.

## Mac app

Uses XcodeGen — run `cd macos && xcodegen generate && scripts/post-xcodegen.sh` after adding/removing Swift files. The post-xcodegen script patches the `AppIcon.icon` file type in the generated `.pbxproj` (XcodeGen doesn't know the `folder.iconcomposer.icon` type).

Bundle ID: `co.snapwell`.

## Architecture patterns

**Fullscreen metadata** starts below the initial media viewport on both platforms and
scrolls into view as regular content.

**Fullscreen hero transitions**: both apps open and return to a visible grid target with a
360 ms timing curve `(0.44, 0.58, 0, 1)`. A custom `HeroFlightView` interpolates one rectangle
for image sizing, the top-aligned crop and position. Each flight keeps its prepared thumbnail
bitmap fixed; full resolution is applied after opening completes. Existing short Reduce Motion
curves and the shrink/fade fallback for an offscreen return target remain in place.

**iOS AppState**: UI state lives in `AppState` (`@Observable @MainActor`), not scattered `@State` on views. Match this pattern for new state.

**Analysis coordination**: AI analysis logic lives in `AnalysisCoordinator` (iOS) and `ImportService` (Mac), NOT in views. Both run one item at a time and check `MediaItem.isRemoved` after every wait, because a deleted model can't be read. Mac imports return before analysis starts; `ImportService` works through one backlog, skips unreadable files and stops on failures that affect every item. `repeatIfBusy` repeats an analysis when guidance arrives during it.

**Video moments** start with a local scan of up to 600 low-resolution frames.
Isolated large visual changes mark cuts. Motion after a pause marks a new interaction.
Continuous movement and still scenes have no periodic boundaries. Up to 48 sections get on-device text recognition on four-frame sheets.
Near-identical sheets reuse recognized text.

AI sees up to `VideoScreens.limit` single frames per video (the "Screens per video" setting, 0 to 16,
4 by default), sent in one request with their times. `VideoSampler.keyTimes` lists the opening and the
strongest changes first, then the times furthest from those. Frames that look like a neighbour are skipped.
Don't combine frames into one image for this: models describe the collage instead of the video. The answer
is a title, one description of the whole video and chapters, which start only where the scene or task changes.
`VideoSampler.moments` attaches chapters to the local sections they start in.
With 0 screens or no API key, only scenes and text are found, plus Apple Intelligence when available,
which sees one frame at a time. A provider that fails or answers unusably leaves an error to retry.
Redo Analysis replaces earlier chapters. When it runs on the device only because of the setting or a
missing key, it adds scenes and text but keeps an earlier description.
Sampling can miss subtle or brief events, especially in long recordings. Existing analysis
is preserved until the user chooses Redo Analysis from the item menu or guidance changes.

An on-device pass can save moments with an empty description. `SavedAnalysis` and
`AnalysisResult.reconciled` hold the merge rule for sidecar writes, sync and migration: the newer
analysis wins, but such a pass never erases a description, and a newer sidecar without `moments`
(written by an older version) doesn't remove local ones. A device with a cloud provider describes a video
that arrived without a description once. Mac 1.1.4 and earlier rewrite sidecars without `moments`.

Both apps persist the optional `moments` array (seconds, title, detail, keywords) with its
parent analysis, including in deferred sidecar edits. Whole-video search includes the
moment text. Opening a result starts at the first interval containing every query term.
Matches spanning intervals and semantic-only results open normally. The scrubber groups
related action titles and ignores unnamed scenes when any are named. It ignores raw OCR headings
from older analyses and stores newly recognized text only as search terms.
Chapter spacing limits clutter without creating periodic boundaries. Search markers
retain exact interval times, including within a chapter. Tap a marker to jump to the
match, select a segment to jump to its start or drag for continuous seeking.
Video metadata displays the description, a horizontally scrolling strip of chapter previews and four tags by default.
Previews use local frames from the playing asset. Selecting a preview returns to the player at the same boundary used on the scrubber. Analyses from
before the single request hold a paragraph per sample. Only the first is shown and all remain indexed.

**Analysis states**: `MediaItem.analysisPhase` drives the details in full screen on both apps, with the
views in `Shared/AnalysisStatus.swift`. Placeholders appear only when there is nothing to show yet. Existing
details stay readable during another analysis, and a failure says why and offers Try Again.

**Apple Intelligence analysis**: `AIProvider.appleIntelligence` persists as `apple_intelligence` with the fixed model identifier `system`. `SystemAppleIntelligenceAnalyzer` is an injectable boundary around Foundation Models availability and vision prompting. On SDK 27 it passes `CGImage` attachments to `LanguageModelSession` and maps a generated structured response into the existing `AnalysisResult`; older SDKs compile the unavailable adapter while deployment targets remain iOS 17 and macOS 15. The adapter bypasses Base64 encoding, API keys, model discovery, HTTP, and network retries.

Provider initialization is versioned with `aiProviderDefaultInitialization_v1`. Resolve synced settings before calling `AIProvider.initializeDefaultIfNeeded`; an existing recognized provider always wins. A new configuration chooses Apple Intelligence when the OS 27 device is eligible even if Apple Intelligence is disabled or its model is downloading, and otherwise chooses OpenAI. Synced Apple Intelligence selections remain selected on unsupported devices. Coordinators leave work unanalyzed while readiness is unavailable, refresh readiness when the app becomes active, and never fall back to a cloud provider.

**Sidecar writes**: ALL sidecar JSON mutations go through `SidecarWriteService` (iOS) or `MetadataSidecarService` (Mac). NEVER write sidecar JSON directly in views.

`Shared/Sync/SidecarWriteService.swift` merges edits on both platforms; Mac code reaches it through
`MetadataSidecarService`. An edit changes only its own fields (for a Space, pass the edited
`SpaceField`s), and a membership change adds or removes only the Spaces that changed, so data from
other devices and unknown fields stay. A waiting analysis gives way to a later one in the file, and
edits to an item whose sidecar and original are gone are dropped. `writeSidecar(for:)`
writes a whole file and is for new items only. Edits to a file that iCloud hasn't downloaded are
journaled in `pending-sidecar-edits.json` and merged when it arrives; until then sync leaves that item
or the Spaces list alone. With no `spaces.json` listed in iCloud, edits wait a minute before a new one
is written, because a new device may not have listed the existing one yet. A new file lists every Space
in the store.

**Mac sync**: `SyncWatcher` compares modification dates (any difference, not only newer ones) and reads
changed sidecars on a background thread. Before applying a file it checks that the file is still the one
it read. File events are ignored while a local change is written, and a sync always follows, so remote
files that land in between are not missed. Sidecars without an original get four retries.

**Comments on images**: people can pin notes to a spot of an image (`Shared/Comments`). Each comment is
its own file, `comments/{itemId}_{commentId}.json`, written by `ImageCommentFiles`, which is reached
through `MetadataSidecarService` or `SidecarWriteService`. They stay out of the item's sidecar and the
SwiftData model, because analysis can't make them again and versions that don't know them must not drop
them, and separate files let two devices comment on the same image. Positions are relative to the image,
from 0 to 1. `ImageCommentStore` holds all comments in memory, reads changed files when the app becomes
active, every five seconds while an image is open and every 30 seconds on the Mac, and asks iCloud for the ones that aren't
downloaded, which can't be edited until then. An unreadable library keeps what is on screen. When two versions of a file conflict, the
latest edit wins. Deleting an item leaves its comments in place, so that Undo brings them back, and they
are removed just before its original leaves the trash for good. `SearchIndexService.commentTexts` adds them to
the search index, and connected AI apps see them in item summaries. `ImageCommentSession` holds what the
viewer is doing. On the Mac, pins show while the pointer is over the image, as faded outlines until it is on them. Leaving a comment that is being written saves it, also when the app goes to the background on iOS or
quits on the Mac, and only Escape discards it. If it can't be saved, it is tried again while the app is open,
as a separate comment when another device changed the same one meanwhile.

**Space canvas**: both apps can show a Space as a board (`SpaceCanvasView`) where items are moved and
resized. `Shared/Canvas` holds the layout rules, storage and camera, and each app has its own views and
input. `SpaceCanvasStore` holds the layouts and saves them with `CanvasFiles`, reached through
`MetadataSidecarService` or `SidecarWriteService`, to `canvas/{spaceId}.json`. They stay out of
`spaces.json` because Mac versions up to 1.1.4 rewrite that file without fields they don't know. Each item
has its own `editedAt`, and the latest edit wins when devices or iCloud conflict versions differ. Positions
Snapwell chose have `editedAt` 0, so any edit replaces them. Nothing is written until someone changes the
layout, a file that isn't downloaded is never replaced, and a damaged file is left alone. Edits that can't
be saved yet are kept in `UserDefaults` and retried, also after a relaunch. As with `spaces.json`, a first
file waits a minute in case iCloud hasn't listed an existing one; on iOS, leaving the app before that can
delay it until the app is next opened. An open canvas checks its file every two
seconds, so another device's changes appear in it. Entries of items that left the Space, and files of
deleted Spaces, stay so that Undo puts them back in place. Layouts saved while iCloud was unavailable are
merged in at launch, and on iOS also when iCloud becomes available. Whether a Space opens as a canvas is
remembered per device. During a drag, `CanvasInteraction` and `CanvasCamera` are read only by the views
they move, so other cards aren't redrawn. Search results always use the grid.
Tidy Up (`CanvasGeometry.tidied`) finds groups by the gaps between items and fits each into a block in
place, trying every way to divide groups of up to 12. On the Mac its toolbar buttons are in `ContentView`,
through `CanvasToolbarState`, so that they come before the grid and canvas switch. On iOS all touches go
through one UIKit view (`CanvasTouchView`), because SwiftUI gestures can't tell these apart: one finger
pans, also from a picture, unless the picture is selected or was held first; two fingers pan and zoom. A
held picture's menu opens when it is let go without moving, because an open menu takes over the finger. The
view also turns off swiping back while the canvas is on screen. Tidy Up, Undo and Show All float at the
bottom.

**Backup and restore**: `Shared/Backup` copies the whole library to a folder that the user picks, such as an
external drive, and brings back what is missing. The Mac backs up daily while it's open, the iPhone when asked.

- `BackupFolder` holds ordinary files: one copy of every library file in the same folders as the library, and in
  `Backups/` two files per backup, a summary and a list of which copy belongs where, with checksums. The
  summary has the checksum of the list. With a damaged list, nothing is restored from that
  backup, and no copies are deleted until it expires. A copy is
  never changed. A file that changed gets a second one, `{name}~{checksum}`, so old backups stay whole. The summary
  is written last, so an interrupted backup is never offered. The next one continues from `.unfinished`.
- It backs up `images/`, `metadata/`, `thumbnails/`, `spaces.json` and the JSON files of every other folder in the
  library. New kinds of library data are therefore included by themselves, if they are named `{itemId}.json`,
  `{spaceId}.json` or `{itemId}_{anything}.json`; restoring uses that name to know what a file belongs to.
  Hidden files, such as the encrypted API keys and the trash, and app settings aren't included.
- Originals are compared by size only, because they never change and iCloud changes their dates. One that is only in
  iCloud is downloaded, copied and made online-only again, twice, because iCloud
  often brings back a file that was evicted right after its download. After three failures in a row the rest wait for the next
  backup, and Settings says how many items are incomplete.
- A library whose folders can't be read stops the backup, also when that happens halfway. An unchanged library
  only updates `checkedAt`.
- Each run reads a thirtieth of the copies again for every day since the last one, so all are read within 30 days
  of regular backups. Damage is repaired while the library still has the file.
- Every backup of the last 30 days is kept, by `checkedAt`, then the latest and the fullest of each month for a
  year, and always the last two. Age counts from the second newest backup, so one wrong clock can't expire the rest.
  This is counted per device, because different libraries can share a folder. An expired backup's summary is renamed
  to `.expired`, then the copies that only marked lists name are deleted. A list with neither a summary nor that mark
  may still be arriving from another device, so its copies stay. Files that Snapwell didn't list are never deleted.
- A lock file keeps two devices from using a folder at the same moment. It is renewed while a backup runs and
  expires after 15 minutes. A device that slept through that stops when another one has taken over.
- `LibraryRestore` only adds. An item is missing when its original or readable sidecar is. An item that is still
  there keeps its current details, also when the backup has other ones. Copies are checked before they are used,
  and an item's sidecar goes last. A restored Space also gets back the items that are still in the library.
  Its layout and other files are added before it, and `SidecarWriteService` journals the Space and all its
  memberships together before writing them, so an interrupted restore never leaves a Space without its items.
  Restoring stops when iCloud lists nothing although the library has files, and asks first when both are empty,
  because a new device may not have received the library yet.
  When the library's own Spaces file is gone or damaged, Spaces that the store still has are written from there.
  Spaces and memberships go through `SidecarWriteService`, so they wait for iCloud like other edits. Missing
  comments and layouts of items and Spaces that are still there are a separate choice, off by default, because
  they were most likely deleted on purpose.
- On a new device the library's folders may not list everything yet. `ICloudListing` asks iCloud which files exist,
  and an item with any part still on its way isn't restored. Without a complete answer, restoring stops with an
  error. A device that is offline may get an incomplete answer that looks complete, so the restore sheet also asks
  people to wait when more than half of the backup is missing.
- The daily backup waits while a restore sheet is open.

**Duplicates**: when something is added on this device, `DuplicateCheck` in `Shared/Duplicates` looks for it among
the items the library already had, and `DuplicateNotice` tells the user. Items that arrive through sync aren't
checked, and the library isn't searched for older duplicates.

- The Mac's `ImportService` and the iPhone's `MainView` pass on the IDs of added items, including those from the
  share sheet, the import folder, the browser extension and AI apps.
- It first compares the content of files with the same size, then compares the item with the 12 that look most
  alike by `ImageLook.print`. It never starts a download, so an online-only original can still match by its
  thumbnail, but not as an exact copy. `ImageLooks` therefore measures every item, not only described ones.
- `DuplicateMatcher` slides one thumbnail over the other at many sizes, then compares the detail where it fits
  best. The same subject, style or layout isn't enough, but one small edited area, such as a label, is allowed.
  Its limits come from trials with altered pictures and a real library.
- Images, GIFs and videos are never mixed. Videos must also have the same length. An item hidden from All Media
  only matches items of the same hidden Space, so that the notice never hides or reveals anything.
- Identical files are told as soon as they are compared, together. Similar pictures follow one at a time. The first
  measuring of a large library can take minutes, and similar pictures wait for it.
- The new item is always added. Remove New first gives the old one its Spaces, and its link when the old one has
  none, through `DuplicateRemoval`, then moves only the new one to the trash. It does nothing when the old original is gone.
  Undo and Redo include what the old one took over. Undo saves the link it removes as
  `removedSourceURL`, so other devices remove that link too. A missing link changes nothing. A Mac on 1.1.4 or earlier
  that has the link can bring it back.
- Comments on the new one move to the old one too, read from their files at that moment. While some are only in
  iCloud, or can't be saved with the old one, the new one stays. After a crop they keep pointing at the same detail.
  One outside the old picture goes to its nearest edge, and all keep their relative position when the thumbnails
  can't be compared. Undo moves them back, and the latest edit wins. When it can't,
  they stay with the old one and a message says so. A comment that another device adds to the new one
  after its removal goes to the trash with it.

**Unavailable Mac library**: `LibraryAvailability` runs before anything uses `MediaStorageService.shared`,
which creates folders. When iCloud was used before and isn't available, or the folders are missing while
the store has items, the window, Settings and AI app access show or report that instead of opening the
library. Opening an empty folder would make sync remove every item from the store.

**What's new tour**: `Shared/WhatsNew.swift` holds the pages and `WhatsNewStore`, and each app has its own view.
The first launch of a version with the tour records whether someone already used Snapwell on this device, before
that launch leaves its own traces. Only then is the tour pending. It opens once, over the library, and waits while
the library is unavailable. A new device counts as a new user. Automation shows it only with
`--snapwell-whats-new 1`. The first page throws confetti once (`Shared/Confetti.swift`, the physics of the home page's
confetti), which lands on the letters of the title and reacts to the pointer or a tap. Reduce Motion turns it off. The Mac tour lets the app quit while it's open
(macOS 15.4 and later), which a sheet otherwise prevents. For a later release's tour, change the pages and the key.

**Space icons**: `Space.symbolName` and `isSymbolManuallySelected` are persisted in
`spaces.json` and round-trip on both platforms. macOS renders and edits the symbol in the
sidebar; iOS preserves the fields without exposing icon UI. After initial sync, macOS batches
Spaces without symbols through `SpaceIconSuggestionCoordinator`, which uses the configured AI
provider and validates results against the curated macOS 15/iOS 17 catalog. Missing, unavailable
or invalid AI results use deterministic title matching and then `folder`. Committed renames only
refresh AI-managed icons; manual choices cancel pending suggestions and remain sticky.

**Animated GIFs** remain images with their original .gif file and a static JPEG thumbnail.
Both apps use the filename to recognize existing GIFs without modifying sidecars. Pointer
previews wait 200 ms, skip remote originals and respect Reduce Motion. Opening a GIF uses
the usual fullscreen download path. Only the settled image animates, leaving hero flights
and neighboring items static. The shared ImageIO decoder reads one frame at a time.

**Supported media types**: Use `SupportedMedia` enum (Mac) for file extensions and UTTypes. Don't define inline extension sets.

**SwiftData saves**: Use `modelContext.saveOrLog()` (not `try? modelContext.save()`). The `saveOrLog()` extension logs errors and asserts in DEBUG to prevent silent data loss.

**`isAnalyzing` is transient** — it's persisted on `MediaItem` but represents in-flight state. Both apps reset stuck flags on launch. Don't add more persisted transient flags; track ephemeral state on coordinators instead.

**One-time nudges (iOS)**: eligibility and "already seen" state live in `NudgeStore` (pure logic over `UserDefaults`, injectable for tests); `MainView.evaluateNudges()` runs after every `loadContent()` and presents at most one. Add new nudges as `Nudge` cases with a rule in `nextNudge`, ordered by priority — never stack two modals.

## MCP server (Mac)

AI apps look up the library and add to it through `snapwell-mcp`, an MCP server that ships in
`Snapwell.app/Contents/MacOS`. Desktop clients start it and use stdio; there is no network listener.

- The helper (`macos/SnapwellMCP`) has its own sandbox and only the shared app group. It handles
  the protocol and forwards each tool call to the app over a Unix socket in the group container.
  It must never print anything else to stdout.
- `LibraryBridgeServer` owns the socket. `LibraryBridgeService` answers from the main SwiftData
  context and the app-level `SearchIndexService` shared with the library window. It never deletes
  items.
- `add_media`, `update_spaces`, `create_space` and `delete_space` are the only tools that write. `add_media` takes a public HTTPS media link or X post and runs
  the normal `ImportService` pipeline, including sidecars and analysis. An agent can be steered by
  text it reads, so `RemoteMediaDownload` refuses other schemes, sign-ins, custom ports and any
  address on this Mac or its local network, checks every redirect, sends no cookies and stops at
  100 MB. The same link is never added twice. For files on
  the Mac it accepts no path. Without a link it returns the `queue/` folder, so an agent can only
  add files that it can already read itself.
  Images attached to a chat take the same route: ChatGPT and Claude don't hand files to local MCP
  servers, but their agents often get the file's path. The tool text tells them to copy it at once.
- `update_spaces` moves up to 50 existing items in or out of Spaces, and `create_space` adds an empty
  one. `delete_space` removes one Space and keeps its items, as deleting it in the app does. Renaming
  and reordering Spaces, and deleting items, stay in the app. Before saving, these tools download the
  files that must be current (only `spaces.json` for `create_space` and `delete_space`), sync the open library window and check that the
  store matches those files, so they can't undo another device's changes. Without a window they refuse. `ContentView` then adds Undo, Space icons and re-analysis for Spaces with guidance.
- `ImportQueue` imports supported files from `queue/` once they stop changing, then removes them.
  It works whether or not the MCP server is on. Files that fail stay in the folder, and online-only
  files are skipped so that a second Mac doesn't import them too.
- Access is off by default (`aiAppAccessEnabled`, device-local). The socket file exists only while
  access is on, including after the app quits, so the helper knows whether to open Snapwell in the
  background or explain that access is off.
- Searches leave out Spaces hidden from All Media unless the request names the Space.
- Search returns one numbered sheet of up to 12 thumbnails, because some clients drop all but the
  first image in a result. Agents can pass `thumbnails: false` for
  text only. Search waits up to 12 seconds for online-only thumbnails,
  because macOS can remove them when the disk is nearly full, and notes any that are missing. `view_reference` returns a larger image and
  downloads an online-only original, as opening it in the app does. Videos return a still frame.
- ChatGPT doesn't show tool images to the user, so it saves copies and links them. The server
  instructions ask for the project folder, because links to a temporary folder didn't open.
- Images are JPEGs of at most 100 KB because Claude limits a tool result to about 150,000 characters.
- `AIAppSetup` gives Claude a generated `.mcpb` that contains only settings and points at the
  helper. For ChatGPT it adds one table to `~/.codex/config.toml` after the user grants that folder.
  Other apps get an `mcpServers` JSON snippet to paste, or the helper path alone.
- Settings > MCP shows Claude and ChatGPT as connected once they have started the helper, and when
  they last got an answer from the library. The helper records both as file dates in the group container
  (`AIAppActivity`), named by the client name in the MCP handshake. Codex counts as ChatGPT. Snapwell
  can't tell when an app removes it.
- Automation builds never open the real socket. Tests use temporary sockets.

## Browser extension

`extension/` saves the whole height of the page in the current tab to the Mac app with one click. Settings > Extension
opens its Chrome Web Store page (`PageCapture.storePage`), and `PageCapture.storeExtensionID` is the ID the store gave it. The store zip
leaves out the manifest's `key`.

To work on the extension, turn on Developer mode in `chrome://extensions`, choose Load unpacked and pick the folder. The `key`
fixes its ID, which only Debug builds of the Mac app accept. In Settings > Extension, click Add first and close the store page.

Capturing:

- It uses `activeTab` and `scripting`, so it can read a page only after the user clicks it.
- `page.js` visits the whole page so late images load, then scrolls one screen at a time. Sticky elements
  return to their place in the layout, fixed ones at the top appear once, and those in the lower half
  (cookie notices, chat buttons) are left out. It restores the page afterwards.
- `background.js` joins the screens and stops if another tab comes to the front, so that tab is never
  captured. Pages stop at 30,000 CSS pixels and images at 80 megapixels, so they still open on an iPhone.
- An app that scrolls a panel instead of the page has that panel extended.
- Browsers block extensions on some pages, including the Chrome Web Store, where people first click the button. A page
  that can't show the message gets a popup under the toolbar button instead (`message.html`).

Saving:

- Settings > Extension lists Chrome and Dia. Add opens the store page in that browser and turns on
  `PageCaptureServer`, so adding the extension is the whole setup. It's off until then.
- The extension sends the PNG and its link to the app over HTTP on 127.0.0.1, at the first free port of three.
  Nothing listens on the network, and this is separate from the MCP server. Chromium lets an extension with
  this host permission connect without asking, and doesn't need a helper or a file in the browser's folder.
- `PageCaptureServer` stores the files in `PageCaptures/` in Application Support. `PageCaptureInbox` imports
  them with their `sourceURL` and removes them once the sidecar exists, which is when the extension hears that
  it's saved. The item keeps the capture's ID, so an import that stopped halfway is finished instead of
  repeated. Failed imports are tried again when Snapwell comes to the front, when another capture arrives and
  at launch.
- The extension stores each capture before sending it. If Snapwell is closed, it keeps the capture for up to 30
  days and tries again every minute. If the user has to do something first, or a capture has waited a day, it
  opens a tab that says what.

Who can use it:

- Websites can send requests to 127.0.0.1, so the server refuses any request whose `Origin` isn't the
  extension or whose `Host` isn't its own address. It never sends CORS headers.
- Another extension with access to 127.0.0.1 can fake that `Origin`, and so can any program on the Mac. So each
  browser also sends a secret that it made itself. Clicking Add lets in the first new secret within 15 minutes;
  any other waits for Allow in Settings. Something that is already trying at that moment could take the place
  of the user's browser, which then shows up as waiting. All it could do is add
  images, which takes space and may be analysed. Turning it off
  forgets every browser.
- A page can be private, so the extension sends nothing until the app has signed a random challenge with a key
  it remembers from the first time it connected. That first time it trusts the first program or other user's
  Snapwell that lets it in. The signature covers the port, so a program on another port can't pass it on. The key is
  in the app group, so every copy of Snapwell on the Mac is recognised.

## Common gotchas

- Check `@Environment(\.accessibilityReduceMotion)` / `UIAccessibility.isReduceMotionEnabled` before spring animations or shimmer effects
- Use `.glassEffect` on macOS 26+ / iOS 26+ with `.ultraThinMaterial` fallback for older versions
- Menu bar commands use `NotificationCenter` to communicate with `ContentView` — add new notifications in `SnapwellApp.swift`
- `NSWindow.allowsAutomaticWindowTabbing = false` — native tab bar is disabled; the app has its own Spaces tab bar

## Import and recovery guarantees

iOS checks for its media and metadata directories before reconciling the local index or
publishing staged imports. A missing or unreadable directory in an established library
keeps media and Spaces indexed locally and shows a retry screen. A new library can start
without these directories, including when it contains only Spaces. Import creates them
when needed. Retry and returning to the foreground recheck the active library.

`ShareStagingStore` publishes media before its sidecar; the extension reports save failures.
Imports from Photos, Files and the share sheet keep the original bytes and extension of the formats in
`MediaFormats` (`OriginalImage` reads the real format and displayed size); other images become PNG.
The extension saves every shared photo and video and follows links only when no media is attached.
`ShareImportService` retains the staged pair until the destination sidecar commits, preserves
existing enriched sidecars and leaves conflicting media staged for recovery. Automation hosts
only import explicitly supplied temporary staging folders, never the real App Group.
Destination media is published through a temporary file before metadata is published atomically.
Retries can finish a media-only import without its staged media and wait for evicted destination
files to download before inspecting them. Staged metadata is removed last after publication.

Local-to-cloud migration removes the local files of every item it copied, even when another one failed,
so a retry can't bring back an item deleted from iCloud since. Items that can't move (missing original, damaged file, sidecar still in
iCloud) stay local and are retried without blocking the rest; the completion flag stays unset meanwhile.
Until iCloud's `spaces.json` can be read, local Spaces wait in the journal of pending Space edits.
At launch iOS migrates before opening iCloud, then opens it even if some items must be retried;
a running app switches its active root unless nothing could move. Mac migrates items from
Application Support before its first sync. Both use `LocalToiCloudMigrationService`.
Originals are copied under a temporary name, so an interrupted copy is never taken for a complete one. Newer local analysis updates only
analysis fields, preserving remote memberships/source metadata. Cleanup removes copied item files
and merged spaces only; unrelated files, pending imports and trash remain local.

`AnalysisRecovery` clears stale persisted analysis flags at load while preserving IDs owned by
the iOS coordinator. Provider services accept isolated HTTP sessions and retry delays; production
uses the normal URL session/backoff, and task cancellation propagates on both platforms.
OpenRouter requests for Gemini 3 Flash use minimal reasoning and a 1,200-token output limit.
Truncation and malformed analysis share a single format retry with a 2,400-token limit for
the affected Gemini 3 Flash request. Video sections use concise default guidance and honor Space guidance.
Apple Intelligence tests inject analyzer fixtures instead of invoking the system model. Its output
uses the same confidence filtering, sidecar writes, search indexing, per-space guidance, and
sampled video-frame merge paths as remote providers.

## Similar items

`SimilarItemsSection`, headed "Related", is a masonry grid below the fullscreen metadata on both platforms, with the library's
column preference and up to 8 matches. `ItemTraits.closest` compares the words and whole names in each item's patterns
and summary. It weighs rare ones most and leaves out finishing details such as cursors and shadows. Items without
analysis have no matches, and the section is hidden when nothing passes the threshold.

A match must also look similar. `ImageLooks` measures each downloaded thumbnail in the background after launch, one at a
time: a Vision feature print for style and composition, plus colors and tone. Results stay in Caches and nothing leaves
the device. Pairs that differ too much in lightness or color are dropped. The rest are scored on description, print and
color relative to what is usual for both items, because plain screens otherwise match everything. Until at least 50
items and half the library are measured, or where Vision isn't available, the description decides alone.

Items hidden from All Media only appear beside items that share a Space with them. Opening a match
places it after the current item in the viewer's own list, so going back returns to where the user was. It
can come from outside the open Space or search. On Mac, hovering uses the library grid's lift, pattern pills, and GIF
and video playback, without its delete button. Videos play inside the tile, because the grid's floating preview sits
under the open item.

## Image colors

`ImagePalette` finds up to six main colors in a thumbnail. It groups pixels in Oklab, where hue separates colors more
than shading does, and each color is one that really occurs in the image, so flat designs keep their exact hex codes.
Small vivid accents are kept. `ImagePalettes` measures downloaded thumbnails in the background after launch,
including those of items without analysis, and keeps the results in Caches. It never writes to sidecars.

The colors are dots in the record beside the description (`ImageColorsRow`); a click copies the hex code. Below, Similar
colors is a second choice beside Related, with dots that narrow it to one color. It lists only colors that another item
has. When no item has the whole palette, it starts with the first of those.

Two palettes are similar only when each has the other's main colors, so a white background alone isn't a match.
`SimilarItems.find(withColorsOf:)` also finds items that have one given color, and hides the same items as Related.

## Search and thumbnail loading

Each query word must match, as the same word in singular or plural or as the start of a word. All its
matches count as one word. Neighbouring words and similar meaning then raise an item's rank.

Imports read descriptive video tags with AVFoundation. Title, description, keywords, comment,
artist, album and genre values are stored verbatim in the optional `embeddedVideoMetadata`
sidecar field and cached in SwiftData. The keyword index combines them with any visual
analysis. Analysis rewrites preserve the field, and a synced sidecar can make these tags
searchable before the video file downloads. The app scans existing videos in the background
after library sync. An empty metadata dictionary records a successful scan with no supported
tags. Missing, evicted or unreadable files remain eligible for a later sync. The backfill
merges the field into the latest sidecar and updates search as tagged videos are scanned.

Mac initial, foreground and filesystem sync use the same existing-item reconciliation rules:
accept missing or newer remote analysis, preserve newer or equal local analysis, and notify
search when analysis changes. Keyword indexing and background embeddings start before automatic
analysis; incremental updates and deletions take precedence over an in-flight embedding snapshot.

iCloud sync on Mac and iOS always fetches metadata and spaces. **Keep thumbnails downloaded**
defaults to on, preserving library-wide preview downloads. **Keep originals downloaded**
preserves the existing device-local `keepFilesLocal` preference and defaults to off.
Turning either switch off stops new background requests for that category and leaves
existing local files intact. Settings estimates each category’s total from logical file
sizes without downloading media or counting the bytes of hidden iCloud placeholders.
Each estimate stays hidden until its scan finds at least one file and a positive size for every file.
Background sync requests originals only while their switch is on.
Fullscreen can fetch an online-only original on either platform.
Sharing and analysis use local originals when the setting is off. Internal Mac
drags can still organize online-only items. Undo on iOS is offered for a few seconds after a delete:
it moves the files back and lets sync add the item from its sidecar. Trash and Undo move online-only files
within the container without downloading them. The 30 days in Trash count from
when a file entered the trash directory, not from its modification date.

Visible cells register demand while waiting for an iCloud preview, even with both switches
off. Scrolling away cancels that demand. The shared queue prioritizes visible thumbnails,
then remaining thumbnails, then originals. Four regular slots allow up to two originals.
Two extra slots are reserved for visible thumbnails when the regular slots are busy.
Opening an online-only item fullscreen pauses new library
download submissions until its original is ready or the viewer stops waiting. Its
thumbnail gets up to 300 ms to load first. iCloud controls transfers it has already
accepted. The viewer keeps the preview, shows download status and offers Retry. Adjacent
previews use local files. The original replaces its preview after the opening animation.

iOS Photos imports and share handoff publish a shared JPEG before the metadata sidecar.
Both platforms can fill a missing preview from a local original. iOS still decodes grid
thumbnails lazily, with memory and disk caching, downsampling and bounded decode concurrency.

## Grid column preferences

On both platforms, each masonry column gives its lazy stack one fixed child per item. Keep the
deletion check inside that child so SwiftUI can estimate deep scroll offsets without
evaluating every item in the column.

Media grids use a device-local preferred maximum column count: 1–4 on iPhone, 1–8 on
iPad and 2–8 on Mac. Defaults are 2 on iPhone and 4 on iPad/Mac. `GridColumnPreferences` owns
persistence and width resolution; iOS exposes it through `AppState`, while Mac injects one
instance into its windows and Settings without sharing window navigation state.
The native SwiftUI slider in Settings applies immediately to All Media, search, and media
inside Spaces; the Spaces overview keeps its own layout. The iOS empty-library ghost grid
follows the preference.

Effective columns account for content width and existing gaps, with minimum card widths of
80 pt on iPhone and 120 pt on iPad/Mac, and at least one column. Narrowing or rotating never
changes the saved preference. Mac migrates the legacy thumbnail size once (Small 6, Medium 4,
Large 3, Extra Large 2); an existing column preference wins. Zoom In/Out adjusts the same
preference, bounded to 2–8. On Mac, saved one-column preferences are raised to two; automatic width
reduction can still use one column. Preferences stay in local UserDefaults and do not sync
with media or AI settings.

## Appearance preferences

Snapwell follows the device's current light or dark appearance by default on Mac and iOS.
Settings can override that behavior with an explicit Light or Dark choice. The preference is
device-local, uses the `appearanceMode` defaults key, and keeps `auto` as the persisted value
for System mode so existing Mac settings remain compatible. Appearance is not synced through
iCloud or `KeySyncService`; the iOS share extension continues to follow its host appearance.

## Library shuffle

The Appearance section in Settings offers a device-local “Shuffle library” toggle, off by
default. `LibraryShufflePreferences` persists only the enabled flag in UserDefaults; iOS
owns it through `AppState`, and Mac shares one instance across windows and Settings.
All Media and media inside Spaces use stable ID-based ranks with a fresh seed on launch
and each off-to-on transition. Refreshing, backgrounding, analysis, imports and deletions
do not reshuffle existing items. Turning shuffle off restores descending `createdAt` order.
Search retains its existing order, including image/video filters and the empty search view.
The Spaces overview retains its own order. Detail browsing receives the grid order, and
explicit ordering changes keep the open item selected by ID.
