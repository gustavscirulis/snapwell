# Snapwell — Your inspiration, organized by AI

Collect anything, search by what you see. An open-source inspiration library for macOS and iOS.

![Snapwell Preview](assets/preview.png)

Built by [@gustavscirulis](https://github.com/gustavscirulis).

## How it works

1. **Import images and videos** — Screenshots, photos, video, web images. Drag in, paste, or share from any app.
2. **AI tags everything** — Every image gets analyzed automatically. Add guidance to focus on what matters to you.
3. **Search by what you see** — Describe an object, a layout, a mood. Snapwell finds the match — no tags or folders needed.

## Built for visual thinkers

- **UI design** — UI patterns, login flows, component states, animations. Build a searchable reference library of interface design.
- **Home improvements** — Interior design ideas, furniture, paint swatches, room layouts. Organize into Spaces per project.
- **Creative inspiration** — Art, typography, photography, fashion, video references. Let AI find connections across your collection.

## Features

- **On-device storage** — All images, metadata, and preferences stay on your devices and your iCloud — not our servers
- **AI-powered analysis** — Categorize and tag on-device with Apple Intelligence, or use OpenAI, Claude, Google Gemini, OpenRouter, or Ollama running locally on your Mac
- **Custom analysis prompts** — Configure AI instructions per Space for tailored categorization
- **Spaces** — Organize images into collections with drag-and-drop and per-Space export
- **Canvas** — Arrange a Space freely: move and resize images, and keep the layout on Mac and iOS
- **Search by content** — Find images based on what AI detected in them, not filenames
- **Comments** — Leave comments on any part of an image and search for them later
- **Related images and colors** — See similar items below the one you have open, copy an image's main colors and find others like them
- **Video moments** — Search for a moment inside a video and jump between chapters
- **Duplicate notice** — See when something you add is already in your library
- **iCloud sync** — Sync your library between Mac and iOS
- **Backup and restore** — Back up your whole library to a drive or folder, daily on Mac, independently of iCloud
- **iOS Share Extension** — Send images and videos to Snapwell from any app
- **Browser extension** — Save full web pages from Chrome or Dia to Snapwell on your Mac
- **MCP server** — Let Claude, ChatGPT and other AI apps on your Mac search, add to and organize your library
- **Images, GIFs and video** — Import, analyze and play them side by side

## Privacy

No subscription. No account. Open source.

Your library lives on your devices and your iCloud — not our servers. Snapwell has zero analytics, zero telemetry, and zero tracking. Apple Intelligence and Ollama analysis stay on-device; cloud analysis goes directly from your device to the provider you choose. See [PRIVACY.md](PRIVACY.md) for details.

## Installation

Download from the [App Store](https://apps.apple.com/us/app/snapwell/id6762541353) (Mac and iOS), or build from source.

### Requirements

On eligible devices running macOS, iOS, or iPadOS 27 or later, Snapwell uses Apple Intelligence for on-device image analysis by default. Apple Intelligence must be enabled and its system model must support image understanding; if it is still downloading, Snapwell leaves media unanalyzed and retries when the app becomes active. Existing provider choices are never replaced.

You can instead use an API key for OpenAI, Anthropic (Claude), Google Gemini, or OpenRouter, or Ollama 0.6+ on Mac with an installed vision model such as `gemma3:4b`. Ollama is Mac-only; items saved on iOS remain unanalyzed until they sync to a Mac configured for Ollama. Snapwell never switches from an unavailable local provider to a cloud provider automatically. The app works without AI too — you just won't get automatic tagging and search.

## File storage

Snapwell stores files in `~/Documents/Snapwell/` or iCloud Drive:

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
