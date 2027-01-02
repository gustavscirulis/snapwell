import type { Metadata } from "next";
import Link from "next/link";

export const metadata: Metadata = {
  title: "Privacy Policy — Snapwell",
  description:
    "How Snapwell handles your library. It is stored on your devices and in your own iCloud, and Snapwell has no server for it.",
  alternates: {
    canonical: "/privacy",
  },
};

export default function PrivacyPage() {
  return (
    <>
      <main className="mx-auto max-w-2xl px-6 py-24 md:py-32">
        <Link
          href="/"
          className="mb-12 inline-flex items-center gap-1.5 text-sm text-muted transition-colors hover:text-foreground"
        >
          <svg
            width="16"
            height="16"
            viewBox="0 0 16 16"
            fill="none"
            className="shrink-0"
          >
            <path
              d="M10 12L6 8L10 4"
              stroke="currentColor"
              strokeWidth="1.5"
              strokeLinecap="round"
              strokeLinejoin="round"
            />
          </svg>
          Back to Snapwell
        </Link>

        <h1 className="t-h2">Privacy Policy</h1>
        <p className="mt-4 text-sm text-muted">Last updated — December 27, 2026</p>

        <div className="mt-12 space-y-10 text-[15px] leading-relaxed text-muted [&_h2]:mb-3 [&_h2]:text-lg [&_h2]:font-medium [&_h2]:text-foreground [&_a]:text-foreground [&_a]:underline [&_a]:underline-offset-2 hover:[&_a]:text-accent [&_strong]:font-medium [&_strong]:text-foreground/80 [&_ul]:list-disc [&_ul]:space-y-1.5 [&_ul]:pl-5">
          <section>
            <h2>Overview</h2>
            <p>
              Snapwell is a <strong>local-first</strong> application. Your media
              files, metadata, and organizational structure are stored on your
              devices and your iCloud. We do not operate servers that collect,
              process, or store your content.
            </p>
          </section>

          <section>
            <h2>Data that stays yours</h2>
            <ul>
              <li>Images and videos you import</li>
              <li>AI-generated descriptions and tags</li>
              <li>Comments you leave on images</li>
              <li>Spaces, organization, and preferences</li>
              <li>Thumbnails and cached data</li>
            </ul>
            <p className="mt-3">
              On Mac, iPhone, and iPad, this lives in the Snapwell folder in your
              own iCloud Drive, or in the app&rsquo;s own folder on your device
              when iCloud isn&rsquo;t available. Backups you turn on are saved
              only to the drive or folder you choose. We never have access to
              any of it.
            </p>
          </section>

          <section>
            <h2>AI analysis</h2>
            <p>
              On eligible devices running macOS, iOS, or iPadOS 27 or later,
              Apple Intelligence can analyze images and sampled video frames
              with Apple&rsquo;s on-device system model. New configurations select
              it automatically when the model supports image understanding;
              existing provider choices are not replaced.
            </p>
            <p className="mt-3">
              With a cloud AI provider, requests go{" "}
              <strong>directly from your device to that provider</strong> using
              your API key — they never pass through Snapwell infrastructure.
              On Mac, you can instead use Ollama, which receives media only at{" "}
              <strong>localhost</strong> on that Mac.
            </p>
            <p className="mt-3">
              If Apple Intelligence or Ollama is unavailable, Snapwell leaves
              the item unanalyzed and retries later. It never sends media to a
              cloud provider automatically.
            </p>
          </section>

          <section>
            <h2>AI apps you connect (Mac)</h2>
            <p>
              Snapwell for Mac includes an optional MCP server that lets AI
              apps on your Mac, such as Claude and ChatGPT, search and view your
              library, add media to it, and organize it into Spaces. It is{" "}
              <strong>off by default</strong>, and AI apps can&rsquo;t delete
              your images or videos through it.
            </p>
            <p className="mt-3">
              The server runs only on your Mac and has no network listener.
              What a connected app reads, including images, descriptions,
              tags, your comments, source links, and Space names, is handled by that app and may be sent to its
              provider under{" "}
              <strong>that provider&rsquo;s privacy policy</strong>. It never
              passes through Snapwell infrastructure. You can turn access off
              at any time in Settings &gt; MCP.
            </p>
            <p className="mt-3">
              When a connected app adds media from a public web link, Snapwell
              downloads the file directly from that site, or through X&rsquo;s
              public post service for X posts.
            </p>
          </section>

          <section>
            <h2>Browser extension</h2>
            <p>
              The optional Snapwell extension for Chrome and Dia captures a web
              page <strong>only when you click its button</strong> or press its
              shortcut. It takes an image of the page, including anything
              you&rsquo;re signed in to see, and the page&rsquo;s link. It
              doesn&rsquo;t read other tabs or your browsing history.
            </p>
            <p className="mt-3">
              The extension uses these only to save the page to your Snapwell
              library, and hands them directly to the Snapwell app on the same
              Mac. They are not sent to us or shared with anyone. If Snapwell is
              closed, the extension keeps the capture in your browser for up to
              30 days until Snapwell can collect it. Once it&rsquo;s in your
              library, it&rsquo;s treated like any other image, including the AI
              analysis you&rsquo;ve set up.
            </p>
            <p className="mt-3">
              The extension&rsquo;s use of this information complies with the
              Chrome Web Store User Data Policy, including the Limited Use
              requirements.
            </p>
          </section>

          <section>
            <h2>iCloud sync</h2>
            <p>
              Snapwell uses your own iCloud Drive to sync your library between
              your Mac, iPhone, and iPad. This sync is managed entirely by Apple
              under their{" "}
              <a
                href="https://www.apple.com/legal/privacy/"
                target="_blank"
                rel="noopener noreferrer"
              >
                privacy policy
              </a>
              . Snapwell does not operate any additional sync service.
            </p>
          </section>

          <section>
            <h2>Analytics &amp; telemetry</h2>
            <p>
              The Snapwell Mac and iOS apps do not include analytics SDKs,
              telemetry, or tracking of any kind. We do not collect usage data,
              crash reports, or device information from the native apps.
            </p>
          </section>

          <section>
            <h2>Website</h2>
            <p>
              The Snapwell website (<strong>snapwell.co</strong>) uses Vercel
              Analytics to measure anonymous page views. No cookies are used and
              no personal data is collected. The website does not use
              third-party advertising trackers.
            </p>
          </section>

          <section>
            <h2>Open source</h2>
            <p>
              Snapwell is open source. You can inspect exactly what data the
              application accesses in the{" "}
              <a
                href="https://github.com/gustavscirulis/snapwell"
                target="_blank"
                rel="noopener noreferrer"
              >
                source code on GitHub
              </a>
              .
            </p>
          </section>

          <section>
            <h2>Contact</h2>
            <p>
              Questions about this policy? Send us a message using the chat
              widget at the bottom of this page.
            </p>
          </section>
        </div>
      </main>

      <footer className="mt-auto border-t border-border px-6 py-8">
        <div className="mx-auto flex max-w-6xl flex-col gap-4 text-xs text-muted sm:flex-row sm:items-center sm:justify-between">
          <div className="flex gap-6">
            <Link
              href="/privacy"
              className="transition-colors hover:text-foreground"
            >
              Privacy
            </Link>
            <a
              href="https://github.com/gustavscirulis/snapwell"
              className="transition-colors hover:text-foreground"
            >
              GitHub
            </a>
          </div>
          <span>
            Built by{" "}
            <a
              href="https://x.com/gustavscirulis"
              className="text-foreground transition-colors hover:text-accent"
            >
              Gustavs Cirulis
            </a>
          </span>
        </div>
      </footer>
    </>
  );
}
