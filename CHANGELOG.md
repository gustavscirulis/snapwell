# Changelog

User-visible changes are recorded as they are implemented. Release manifests under
`releases/` track submission and distribution separately for macOS and iOS.

## Unreleased

### macOS

- [mac-whats-new-tour] See a short tour of what's new the first time you open Snapwell after updating to 2.0.
- [library-backup] Back up your whole library to a drive or folder every day, independently of iCloud, and restore missing items and Spaces with their descriptions, comments and canvas layouts. Backups are ordinary files, kept for a month and then monthly for a year. Set it up in Settings > Backup.
- [mac-image-comments] Leave comments on any part of an image. Press C or right-click in full screen. Find the image again by searching for your words. Comments sync between your devices, and connected AI apps can read them.
- [macos-duplicate-notice] When you add something your library already has, or a cropped, resized or slightly changed version of it, Snapwell tells you. Show opens the one you had. Remove New moves only the one you just added to the Trash, puts the one you had in the same Space and keeps your comments. You can undo it.
- [mac-open-item-deleted] Fix a crash in full screen when the open item, or the one next to it, is deleted on another device.
- [mcp-search-deleted-item] Fix a crash when an item is deleted while a connected AI app is searching your library.
- [mac-redo-analysis-key] See what's missing when you choose Redo Analysis without an AI provider set up.
- [mac-openrouter-recommended] Choose Recommended for OpenRouter in Settings, and see it when it's in use, for example after choosing it on your iPhone.
- [mac-provider-key-mixup] Clear a key you typed but didn't save when you switch AI provider, so it can't be saved for the wrong one, and ignore spaces around a pasted key.
- [mac-find-focus] Press Cmd-F to go to the search field at any time, including after opening an item or a search result.
- [macos-video-chapters] Group related video steps on the scrubber and keep recognized text searchable without showing it as a chapter title. Select a search dot to jump directly to the matching moment.
- [macos-video-screens] Choose the most screens AI looks at in each video. Descriptions cover the whole video, and chapters start only where something changes. Choose 0 to analyze videos on your device only.
- [macos-analysis-states] See placeholders while an item is analyzed for the first time, keep its details readable while it's analyzed again, and see why an analysis failed with a button to try again.
- [macos-openrouter-truncation] Reduce reasoning overhead for Gemini 3 Flash on OpenRouter and retry incomplete results once with a higher response limit.
- [macos-video-moments] Search for a scene or interaction, open the video at the first matching moment and jump between chapters on the scrubber. Playback controls use Liquid Glass on version 26 and later. Video details show a description, a strip of chapter previews and expandable tags. Select a chapter to return to the player at that point. Chapters follow scene changes and interactions. Choose Redo Analysis to update previously analyzed videos.
- [mac-grid-deleted-item] Fix a crash in the grid when an item is deleted while the grid is being drawn.
- [space-canvas] Switch a Space from the grid to a canvas, where you can move and resize images freely. Tidy Up lines up the images in each group you've made, and layouts sync between your Macs.
- [browser-full-page-capture] Save the full height of any web page to Snapwell with one click in Chrome or Dia, together with its link. Add it in Settings > Extension.
- [mac-library-unavailable] Show a message with Try Again when iCloud Drive or the library folder isn't available, instead of an empty library.
- [mac-merge-edits] Keep Spaces, analysis and guidance saved on your iPhone when you edit the same items or Spaces on your Mac, including edits made before iCloud finishes downloading.
- [mac-old-library-move] Keep every original when an old library can't be moved completely, for example because the disk is full, and try again at the next launch.
- [mac-sync-reliability] Pick up changes from other devices that arrive while you are editing or importing on your Mac.
- [mac-activation-speed] Switch back to Snapwell faster with a large library, because only changed files are read again.
- [mac-local-items-to-icloud] Move items saved while iCloud was unavailable into your iCloud library once it's back.
- [search-close-words] Find items with singular and plural words, and rank items where your words appear together or match in meaning first.
- [mac-import-speed] See imports finish straight away, while analysis continues in the background.
- [mac-analysis-reliability] Continue analysis after a file that can't be read, analyse an item again when it joins a Space with guidance during analysis, and stop when it's deleted.
- [large-library-search] Add and remove items without rebuilding the whole search index.
- [mac-text-shortcuts] Use Undo, Redo and Cmd-Delete on the text you're editing, instead of on your library.
- [mac-thumbnail-memory] Use less memory while loading thumbnails.
- [mcp-server] Connect Claude, ChatGPT and other AI apps to your library with the built-in MCP server, so they can search it, view it, add images, GIFs and videos from web links, X posts or files on your Mac, and organise items into Spaces. Set it up in Settings > MCP. They can't delete images or videos.
- [mcp-connected-status] See in Settings > MCP when Claude and ChatGPT are connected, and when they last used your library.
- [mcp-delete-spaces] Ask Claude, ChatGPT or another connected AI app to delete a Space. Its images and videos stay in your library, and you can undo it while Snapwell's window stays open.
- [mcp-chat-images] AI apps now know how to save an image you attach to a chat, when the app keeps it as a file on your Mac. ChatGPT may ask for permission first.
- [import-queue] Drop images, GIFs or videos into the `queue` folder in your Snapwell storage folder, and Snapwell imports them automatically.
- [animated-gifs] Hover over a downloaded GIF to preview it, or open it to play full screen. Existing GIFs work too.
- [mac-tall-image-top] See the top edge and rounded corners of tall images in full screen, instead of having them hidden behind the toolbar.
- [mac-space-click-closes-item] Click a Space or All in the sidebar while an item is open in full screen to close the item and show that Space, including the one you're already in.
- [mac-grid-hang] Reduce freezes when scrolling deep into a large library.


- [library-sync-and-search] Preserve hidden Space memberships when the Spaces index cannot be read and update search faster as media changes.

- [sidebar-all-icon-tint] Match the All icon to the monochrome Space icons on macOS 26.
- [space-icons] Choose SF Symbol icons from a curated grid for Spaces in the sidebar, with automatic title-based AI suggestions and reliable local fallbacks.

- [fullscreen-metadata-reveal] Reveal fullscreen metadata in reading order once scrolling brings its title into view, with a readable stagger that plays once per session and respects Reduce Motion.

- [remote-analysis-sync] Pick up missing or newer analysis from iCloud and refresh search results.
- [search-before-analysis] Make existing content searchable while automatic analysis runs.
- [cancel-analysis-retry] Stop pending analysis retries when the task is cancelled.
- [accessible-media-actions] Open media and reach its actions more reliably with accessibility tools.

### iOS

- [ios-whats-new-tour] See a short tour of what's new the first time you open Snapwell after updating to 2.0.
- [ios-library-backup] Back up your whole library to a USB drive or a folder in Files, independently of iCloud, and restore missing items and Spaces with their descriptions, comments and canvas layouts. Find it in Settings > Back Up and Restore.
- [ios-image-comments] Leave comments on any part of an image. Touch and hold in full screen. Find the image again by searching for your words. Comments sync between your devices.
- [ios-open-item-deleted] Fix a crash in full screen when the open item, or the one next to it, is deleted on another device.
- [ios-analysis-upload-size] Analyze large images faster on iPhone and iPad, by sending your AI provider a smaller copy.
- [ios-search-keyboard] Close the keyboard when you open a search result, so it doesn't cover the image.
- [ios-duplicate-notice] When you add something your library already has, or a cropped, resized or slightly changed version of it, Snapwell tells you. Show opens the one you had. Remove moves only the one you just added to the Trash, puts the one you had in the same Space and keeps your comments. You can undo it.
- [ios-video-chapters] Group related video steps on the scrubber and keep recognized text searchable without showing it as a chapter title. Select a search dot to jump directly to the matching moment.
- [ios-video-screens] Choose the most screens AI looks at in each video. Descriptions cover the whole video, and chapters start only where something changes. Choose 0 to analyze videos on your device only.
- [ios-analysis-states] See placeholders while an item is analyzed for the first time, keep its details readable while it's analyzed again, and see why an analysis failed with a button to try again.
- [ios-openrouter-truncation] Reduce reasoning overhead for Gemini 3 Flash on OpenRouter and retry incomplete results once with a higher response limit.
- [ios-video-moments] Search for a scene or interaction, open the video at the first matching moment and jump between chapters on the scrubber. Playback controls use Liquid Glass on version 26 and later. Video details show a description, a strip of chapter previews and expandable tags. Select a chapter to return to the player at that point. Chapters follow scene changes and interactions. Choose Redo Analysis to update previously analyzed videos.
- [ios-video-loop-sound] Loop full-screen videos, and choose whether they play with sound in Settings.
- [ios-space-canvas] Arrange a Space on a canvas on your iPhone too. Hold an image to move it, resize the selected one from its corner, and pinch to zoom. Layouts are shared with your Mac.
- [search-close-words-ios] Find items with singular and plural words, and rank items where your words appear together or match in meaning first.
- [ios-delete-during-analysis] Delete an item during analysis without leaving its details behind.
- [large-library-search-ios] Add and remove items without rebuilding the whole search index.
- [ios-undo-delete] Undo a delete from the message that appears after it.
- [ios-grid-voiceover] Hear each item's description, size and status in the grid with VoiceOver.
- [ios-grid-scrolling] Reduce freezes when scrolling deep into a large library.
- [ios-original-photos] Keep photos in their original format when importing from Photos, Files or the share sheet, instead of converting them to much larger PNG files. Originals keep the details your camera saved, such as date and location.
- [ios-share-several] Save every photo and video you share at once, keep the web page they came from, and report links that can't be opened.
- [ios-local-items-to-icloud] Move all items saved without iCloud into your iCloud library, including MOV videos, even when one item is missing its file.
- [ios-sync-responsiveness] Keep scrolling smooth while a large library syncs, and stop checking endlessly for files that aren't in the library.
- [animated-gifs-ios] Play GIFs full screen, preview them with an iPad pointer, and keep animation when importing from Photos, Files, or the share sheet.

- [library-sync-and-search-ios] Keep fullscreen images at original quality and preserve transparency. Improve large-library sync and keep search current when analysis finishes during indexing.

- [synced-import-previews] Publish shared thumbnails for imported photos and shared media.
- [missing-library-recovery] Show a retry screen when the library folder is unavailable and preserve the local media and Space index until it can be read again.
- [lazy-thumbnails] Load thumbnails as grid cells appear instead of prefetching the whole library on refresh.
- [partial-share-recovery] Resume partial shared-media imports and wait for existing iCloud files to download before retrying.
- [share-import-recovery] Keep shared images and videos recoverable when saving or importing is interrupted.
- [safe-local-migration] Preserve local media when iCloud migration fails, and retain remote organization when merging newer analysis.

### Both

- [image-colors] See an item's main colors in its details, copy their codes, and find other items with similar colors.
- [similar-items] See related images and videos from your library, matched by subject and look, in a grid below an item's details in full screen, and open one to keep exploring.
- [delete-online-only-media] Delete media whose original is only in iCloud, without opening or downloading it first.
- [trash-retention] Keep deleted media in Trash for the full 30 days, however old the file is.
- [thumbnail-priority] Load visible iCloud previews first. Settings now separates thumbnail and original downloads and shows estimated storage for each when all file sizes in that category are known.

- [fullscreen-metadata-scroll] Scroll to fullscreen metadata without a staggered reveal animation.
- [icloud-detail-preview] Fetch thumbnails across the library and prioritize fullscreen downloads, with a preview and Retry while waiting. With Keep files downloaded off, fullscreen fetches originals on demand.
- [embedded-video-search] Find videos by their embedded title, description, keywords, comment, artist, album and genre, even with AI analysis disabled. Existing videos are scanned in the background.

- [system-aware-appearance] Follow each device's light or dark appearance by default, with device-local System, Light and Dark choices in Settings.
- [apple-intelligence-analysis] Analyze images and sampled video frames on-device with Apple Intelligence on eligible OS 27 devices. New configurations select it automatically when supported, while existing and iCloud-synced provider choices stay unchanged.
- [fullscreen-hero-motion] Open and close fullscreen media with a smooth eased transition, keeping the image and its crop synchronized on iOS.
- [library-shuffle] Shuffle media in All Media and Spaces from Settings, or turn shuffle off to return to newest first.
- [grid-columns] Adjust media-grid columns with a native slider in Settings: 1–4 on iPhone, 1–8 on iPad and 2–8 on Mac. Layouts adapt to available space.

## Website

- [site-examples] Refresh the website examples with a static illustration, a monochrome focus timer and a matte black slatted TV wall.

## Releases

See the platform/version manifests under `releases/`. Earlier changes remain in Git
history; this ledger begins with the agent-workflow setup and does not claim past releases.
