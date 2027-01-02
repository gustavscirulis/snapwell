# Snapwell

**Everything you save, tagged automatically.**

An inspiration library for designers, on Mac, iPhone and iPad. Save images and videos, and find them later by what's in the picture. Free, open source, and no account.

![Snapwell on Mac and iPhone, showing a grid of saved images and videos](assets/preview.png)

Built by [@gustavscirulis](https://github.com/gustavscirulis).

## How it works

1. **Collect anything.** Drag, paste or share in screenshots, photos, GIFs and videos, without cluttering your photo library.
2. **AI describes and tags it.** Every item gets a description and tags in the background. You never have to file anything.
3. **Find it by describing it.** Search for an object, a layout or a mood, even when you forgot where you saw it.

## What designers keep in it

- **Interfaces:** login flows, component states, animations and whole web pages
- **Brand and graphic work:** posters, type, packaging and illustration
- **Everything else worth remembering:** photography, film stills, interiors and furniture

## Features

**Collect and arrange**

- **Spaces:** group images into collections, such as App design or Posters. An image can be in more than one.
- **Canvas:** arrange the images in a Space side by side, or build a moodboard. The layout is the same on all your devices.
- **Browser extension:** save a whole web page from Chrome or Dia to Snapwell on your Mac.
- **Share from any app:** send images and videos to Snapwell from the share sheet on iPhone and iPad.
- **Comments:** pin a note to part of an image, then search for it.
- **Duplicate notice:** see when something you add is already in your library.

**Find it again**

- **Search by what's in the picture,** not by filename.
- **Colors:** copy an image's main colors, or find others that share them.
- **Video search:** describe a moment, and the video opens right there. Jump between chapters.
- **Related images:** see similar items below the one you have open.
- **MCP server:** let Claude, ChatGPT and other AI apps on your Mac search, add to and organize your library.

**Choose your AI**

- **On your device:** Apple Intelligence on supported devices, or Ollama on your Mac.
- **With your own key:** OpenAI, Claude, Google Gemini or OpenRouter.
- **Custom instructions:** tell AI what to note, such as the typeface, the layout or the mood, for the whole library or for one Space.

**Keep it**

- **iCloud sync:** one library on your Mac, iPhone and iPad.
- **Backup and restore:** back up the whole library to a drive or folder, daily on Mac, independently of iCloud.

## Privacy

No account, no subscription and no tracking.

Your library is stored on your devices and in your own iCloud. Snapwell has no server for it. With Apple Intelligence or Ollama, analysis stays on your device. With your own key, images go straight to the company you choose. See [PRIVACY.md](PRIVACY.md) for details.

## Installation

Download from the [App Store](https://apps.apple.com/us/app/snapwell/id6762541353) (Mac and iOS), or build from source.

### Requirements

On eligible devices running macOS, iOS, or iPadOS 27 or later, Snapwell uses Apple Intelligence for on-device image analysis by default. Apple Intelligence must be enabled and its system model must support image understanding; if it is still downloading, Snapwell leaves media unanalyzed and retries when the app becomes active. Existing provider choices are never replaced.

You can instead use an API key for OpenAI, Anthropic (Claude), Google Gemini, or OpenRouter, or Ollama 0.6+ on Mac with an installed vision model such as `gemma3:4b`. Ollama is Mac-only; items saved on iOS remain unanalyzed until they sync to a Mac configured for Ollama. Snapwell never switches from an unavailable local provider to a cloud provider automatically. AI is optional. Without it, you can still save, arrange and browse, but items don't get descriptions and tags.

## File storage

Snapwell stores files in the Snapwell folder in your iCloud Drive, or in the app's own folder on your device when iCloud isn't available:

- `images/` — Media files (PNG, MP4, etc.)
- `metadata/` — JSON sidecar for each media item
- `thumbnails/` — Generated thumbnails
- `spaces.json` — Space definitions and AI prompt configuration
- `canvas/` — Canvas layouts
- `comments/` — Comments on images
- `.trash/` — Deleted items (auto-emptied after 30 days)
- `queue/` — Drop images, GIFs or videos here and the Mac app imports them

## Development

Snapwell is built with Swift 6, SwiftUI, and SwiftData. The Mac app uses [XcodeGen](https://github.com/yonaskolb/XcodeGen) for project generation.

### macOS

```sh
cd macos
xcodegen generate && scripts/post-xcodegen.sh
open Snapwell.xcodeproj
```

### iOS

```sh
open ios/Snapwell.xcodeproj
```

### Running tests

```sh
bash scripts/setup.sh
./dev.sh doctor
./dev.sh test --platform changed --suite all
./dev.sh test --suite core # Regression tests without an app host or simulator
```

See [testing](docs/testing.md) for isolated native UI tests and result artifacts,
[releases](docs/releases.md) for changelog-driven App Store publishing, and
[agent workflow](docs/workflows/agent-loop.md) for handoffs and review.

## Contributing

Contributions welcome — open a Pull Request or file an issue.

## License

This project is licensed under the GNU General Public License v3.0 — see [LICENSE](LICENSE) for details. As an additional permission under GPL-3.0 section 7, this software may be distributed through the Apple App Store.

## Acknowledgments

- Built entirely with [Claude Code](https://claude.ai/code) by Anthropic
- App icon by [Midjourney](https://www.midjourney.com/)
- AI analysis powered by Apple Intelligence, [OpenAI](https://openai.com/), [Anthropic](https://anthropic.com/), [Google Gemini](https://deepmind.google/technologies/gemini/), [OpenRouter](https://openrouter.ai/), and [Ollama](https://ollama.com/)
