# Snapwell Privacy Policy

**Last updated:** December 27, 2026

Snapwell is a local-first media library app. Your privacy is fundamental to how Snapwell is built.

## Data Storage

All your media files, metadata, and thumbnails are stored on your devices and your personal iCloud Drive — not on our servers. Snapwell does not operate any backend infrastructure and has no access to your data.

- **Media files** are stored in the Snapwell folder in your iCloud Drive, or in the app's own folder on your device when iCloud isn't available.
- **App preferences** are stored locally using UserDefaults on your device.
- **Backups** you turn on are copies of your library, saved only to the drive or folder you choose. They don't include API keys.
- **API keys** you provide are stored locally on your Mac and optionally synced to your iOS device via your iCloud Drive using AES-GCM encryption.

## AI Analysis (Optional)

On eligible devices running macOS, iOS, or iPadOS 27 or later, Snapwell can analyze images and sampled video frames with Apple Intelligence. The media is passed directly to Apple's on-device system model through the Foundation Models framework and is not sent to Snapwell or a third-party AI provider. Apple Intelligence is selected by default only for a new configuration on a compatible device. You can change providers at any time.

If you choose a cloud AI provider, Snapwell sends your images directly to that provider using your own API key:

- **OpenAI** (api.openai.com)
- **Anthropic** (api.anthropic.com)
- **Google Gemini** (generativelanguage.googleapis.com)
- **OpenRouter** (openrouter.ai)

Images and sampled video frames are sent directly from your device to the provider's API using your personal API key. Snapwell does not proxy, store, or have access to this data in transit. Each provider's own privacy policy governs how they handle your data.

On Mac, you can instead choose Ollama. Snapwell then sends images and sampled video frames only to Ollama running at `localhost` on that Mac. Items saved on iOS remain unanalyzed until they sync to the Mac. Ollama models are installed and managed separately by you.

When a selected on-device provider is unavailable, Snapwell leaves the media unanalyzed and retries later. It never sends that media to a cloud provider automatically. You can disable cloud analysis by removing your API key, or disable local analysis by choosing another provider, turning off Apple Intelligence, or stopping Ollama.

## MCP Server (Optional, Mac)

Snapwell includes an MCP server that lets AI apps on your Mac, such as Claude and ChatGPT, search, view, add to and organize your Snapwell library. This is off by default. When you turn it on in Settings > MCP, apps you connect can request descriptions, tags, your comments, Space names, source links and resized images. They can also ask Snapwell to add an image, GIF or video from a public web link, which Snapwell downloads directly from that site (or through X's public post service for X posts). AI apps that can already use files on your Mac can also add them by copying them into Snapwell's `queue` folder. They can create Spaces, move items in and out of them, and delete Spaces, which keeps the items in your library. They cannot delete items, and Snapwell does not give them access to other files on your Mac.

Snapwell answers these requests on your Mac and does not send your library to its own servers. The AI app receives whatever it requests and normally sends it to the company that runs it, such as Anthropic or OpenAI, under that company's privacy policy. Turn the setting off to stop all access.

## Browser Extension (Optional)

The Snapwell extension for Chrome and Dia captures a web page only when you click its button or press its shortcut. It takes an image of the page, including anything you're signed in to see, and the page's link. It doesn't read other tabs or your browsing history.

The extension uses these only to save the page to your Snapwell library, and hands them directly to the Snapwell app on the same Mac. They are not sent to us or shared with anyone. If Snapwell is closed, the extension keeps the capture in your browser for up to 30 days until Snapwell can collect it. Once it's in your library, it's treated like any other image, including the AI analysis you've set up.

The extension's use of this information complies with the Chrome Web Store User Data Policy, including the Limited Use requirements.

## Data Collection

Snapwell collects **no analytics, telemetry, or usage data**. There are:

- No crash reporting SDKs
- No analytics frameworks
- No advertising identifiers
- No user tracking of any kind

## Third-Party Services

Snapwell does not include any third-party SDKs. All network requests are made using Apple's built-in frameworks (URLSession) directly to the services listed above or to Ollama on your Mac, only when you explicitly configure them.

When importing media from X/Twitter URLs, Snapwell accesses Twitter's public syndication API to retrieve the media you requested.

## iCloud Sync

Snapwell uses your personal iCloud Drive to sync media and settings between your Mac and iOS devices. This sync happens entirely through Apple's iCloud infrastructure using your Apple Account. Snapwell has no server-side component and cannot access your iCloud data.

## Children's Privacy

Snapwell is not directed at children under 13 and does not knowingly collect personal information from children.

## Changes

We may update this policy from time to time. The latest version will always be available at [snapwell.co/privacy](https://snapwell.co/privacy).

## Contact

If you have questions about this privacy policy, send us a message using the chat widget at [snapwell.co](https://snapwell.co).
