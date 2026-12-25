import Image from "next/image";
import Link from "next/link";
import { HeroVideo } from "./hero-video";

const APP_STORE = "https://apps.apple.com/us/app/snapwell/id6762541353";
const GITHUB = "https://github.com/gustavscirulis/snapwell";
const MCP_GUIDE =
  "https://intercom.help/snapwell/en/articles/19263778-connect-claude-chatgpt-and-other-ai-apps-to-snapwell";

const steps = [
  {
    title: "Collect anything",
    body: "Screenshots, photos, animated GIFs, and videos. Drag in, paste, or share from any app on Mac and iPhone.",
  },
  {
    title: "AI describes and tags it",
    body: "AI writes a description and tags for every item on its own, in the background. Add per-space guidance to point it at what you care about.",
  },
  {
    title: "Find it by describing it",
    body: "Search for an object, a layout, or a mood. Find videos by their embedded titles, keywords, or credits, too.",
  },
];

const requests = [
  {
    title: "Find references",
    prompt: "Find dark buttons in my Snapwell library.",
    body: "They see the images, not just the tags.",
  },
  {
    title: "Save new ones",
    prompt: "Save this X post to Snapwell.",
    body: "Images, GIFs, and videos, described and tagged like everything else.",
  },
  {
    title: "Organize Spaces",
    prompt: "Move my unsorted house photos to Architecture.",
    body: "Sort items into Spaces, or create new ones.",
  },
];

const library = [
  {
    src: "/library/ui.webp",
    alt: "A product interface with a sidebar, a conversation panel and a structured procedure editor",
    title: "UI design",
    body: "Patterns, flows, states, animations.",
  },
  {
    src: "/library/interior.webp",
    alt: "A living room with a slatted walnut feature wall, concealed lighting and a low black console",
    title: "Home projects",
    body: "Interiors, furniture, paint, layouts.",
  },
  {
    src: "/library/creative.webp",
    alt: "An abstract 3D composition of a sphere, slab and disc in warm and cool gradients",
    title: "Creative reference",
    body: "Art, typography, photography, film.",
  },
];

const facts = [
  { k: "Price", v: "Free. No trial, no paid tier." },
  { k: "Storage", v: "Plain files in your Documents folder." },
  { k: "Sync", v: "Your own iCloud, Mac to iPhone." },
  { k: "Analysis", v: "Apple Intelligence where supported, your own API key, or Ollama on Mac." },
  { k: "Tracking", v: "None in the apps. No telemetry." },
  { k: "Platforms", v: "macOS 15+, iOS 17+, iPhone and iPad." },
];

function AppleMark({ className }: { className?: string }) {
  return (
    <svg viewBox="0 0 384 512" fill="currentColor" aria-hidden className={className}>
      <path d="M318.7 268.7c-.2-36.7 16.4-64.4 50-84.8-18.8-26.9-47.2-41.7-84.7-44.6-35.5-2.8-74.3 20.7-88.5 20.7-15 0-49.4-19.7-76.4-19.7C63.3 141.2 4 184.8 4 273.5q0 39.3 14.4 81.2c12.8 36.7 59 126.7 107.2 125.2 25.2-.6 43-17.9 75.8-17.9 31.8 0 48.3 17.9 76.4 17.9 48.6-.7 90.4-82.5 102.6-119.3-65.2-30.7-61.7-90-61.7-91.9zm-56.6-164.2c27.3-32.4 24.8-61.9 24-72.5-24.1 1.4-52 16.4-67.9 34.9-17.5 19.8-27.8 44.3-25.6 71.9 26.1 2 49.9-11.4 69.5-34.3z" />
    </svg>
  );
}

function GitHubMark({ className }: { className?: string }) {
  return (
    <svg viewBox="0 0 16 16" fill="currentColor" aria-hidden className={className}>
      <path d="M8 0C3.58 0 0 3.58 0 8c0 3.54 2.29 6.53 5.47 7.59.4.07.55-.17.55-.38 0-.19-.01-.82-.01-1.49-2.01.37-2.53-.49-2.69-.94-.09-.23-.48-.94-.82-1.13-.28-.15-.68-.52-.01-.53.63-.01 1.08.58 1.23.82.72 1.21 1.87.87 2.33.66.07-.52.28-.87.51-1.07-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 0 0 .67-.21 2.2.82.64-.18 1.32-.27 2-.27s1.36.09 2 .27c1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.75-3.65 3.95.29.25.54.73.54 1.48 0 1.07-.01 1.93-.01 2.2 0 .21.15.46.55.38A8.01 8.01 0 0 0 16 8c0-4.42-3.58-8-8-8z" />
    </svg>
  );
}

function ClaudeMark({ className }: { className?: string }) {
  return (
    <svg viewBox="0 0 24 24" fill="currentColor" aria-hidden className={className}>
      <path d="m4.7144 15.9555 4.7174-2.6471.079-.2307-.079-.1275h-.2307l-.7893-.0486-2.6956-.0729-2.3375-.0971-2.2646-.1214-.5707-.1215-.5343-.7042.0546-.3522.4797-.3218.686.0608 1.5179.1032 2.2767.1578 1.6514.0972 2.4468.255h.3886l.0546-.1579-.1336-.0971-.1032-.0972L6.973 9.8356l-2.55-1.6879-1.3356-.9714-.7225-.4918-.3643-.4614-.1578-1.0078.6557-.7225.8803.0607.2246.0607.8925.686 1.9064 1.4754 2.4893 1.8336.3643.3035.1457-.1032.0182-.0728-.164-.2733-1.3539-2.4467-1.445-2.4893-.6435-1.032-.17-.6194c-.0607-.255-.1032-.4674-.1032-.7285L6.287.1335 6.6997 0l.9957.1336.419.3642.6192 1.4147 1.0018 2.2282 1.5543 3.0296.4553.8985.2429.8318.091.255h.1579v-.1457l.1275-1.706.2368-2.0947.2307-2.6957.0789-.7589.3764-.9107.7468-.4918.5828.2793.4797.686-.0668.4433-.2853 1.8517-.5586 2.9021-.3643 1.9429h.2125l.2429-.2429.9835-1.3053 1.6514-2.0643.7286-.8196.85-.9046.5464-.4311h1.0321l.759 1.1293-.34 1.1657-1.0625 1.3478-.8804 1.1414-1.2628 1.7-.7893 1.36.0729.1093.1882-.0183 2.8535-.607 1.5421-.2794 1.8396-.3157.8318.3886.091.3946-.3278.8075-1.967.4857-2.3072.4614-3.4364.8136-.0425.0304.0486.0607 1.5482.1457.6618.0364h1.621l3.0175.2247.7892.522.4736.6376-.079.4857-1.2142.6193-1.6393-.3886-3.825-.9107-1.3113-.3279h-.1822v.1093l1.0929 1.0686 2.0035 1.8092 2.5075 2.3314.1275.5768-.3218.4554-.34-.0486-2.2039-1.6575-.85-.7468-1.9246-1.621h-.1275v.17l.4432.6496 2.3436 3.5214.1214 1.0807-.17.3521-.6071.2125-.6679-.1214-1.3721-1.9246L14.38 17.959l-1.1414-1.9428-.1397.079-.674 7.2552-.3156.3703-.7286.2793-.6071-.4614-.3218-.7468.3218-1.4753.3886-1.9246.3157-1.53.2853-1.9004.17-.6314-.0121-.0425-.1397.0182-1.4328 1.9672-2.1796 2.9446-1.7243 1.8456-.4128.164-.7164-.3704.0667-.6618.4008-.5889 2.386-3.0357 1.4389-1.882.929-1.0868-.0062-.1579h-.0546l-6.3385 4.1164-1.1293.1457-.4857-.4554.0608-.7467.2307-.2429 1.9064-1.3114Z" />
    </svg>
  );
}

function ChatGPTMark({ className }: { className?: string }) {
  return (
    <svg viewBox="0 0 24 24" fill="currentColor" aria-hidden className={className}>
      <path d="M22.2819 9.8211a5.9847 5.9847 0 0 0-.5157-4.9108 6.0462 6.0462 0 0 0-6.5098-2.9A6.0651 6.0651 0 0 0 4.9807 4.1818a5.9847 5.9847 0 0 0-3.9977 2.9 6.0462 6.0462 0 0 0 .7427 7.0966 5.98 5.98 0 0 0 .511 4.9107 6.051 6.051 0 0 0 6.5146 2.9001A5.9847 5.9847 0 0 0 13.2599 24a6.0557 6.0557 0 0 0 5.7718-4.2058 5.9894 5.9894 0 0 0 3.9977-2.9001 6.0557 6.0557 0 0 0-.7475-7.0729zm-9.022 12.6081a4.4755 4.4755 0 0 1-2.8764-1.0408l.1419-.0804 4.7783-2.7582a.7948.7948 0 0 0 .3927-.6813v-6.7369l2.02 1.1686a.071.071 0 0 1 .038.052v5.5826a4.504 4.504 0 0 1-4.4945 4.4944zm-9.6607-4.1254a4.4708 4.4708 0 0 1-.5346-3.0137l.142.0852 4.783 2.7582a.7712.7712 0 0 0 .7806 0l5.8428-3.3685v2.3324a.0804.0804 0 0 1-.0332.0615L9.74 19.9502a4.4992 4.4992 0 0 1-6.1408-1.6464zM2.3408 7.8956a4.485 4.485 0 0 1 2.3655-1.9728V11.6a.7664.7664 0 0 0 .3879.6765l5.8144 3.3543-2.0201 1.1685a.0757.0757 0 0 1-.071 0l-4.8303-2.7865A4.504 4.504 0 0 1 2.3408 7.872zm16.5963 3.8558L13.1038 8.364 15.1192 7.2a.0757.0757 0 0 1 .071 0l4.8303 2.7913a4.4944 4.4944 0 0 1-.6765 8.1042v-5.6772a.79.79 0 0 0-.407-.667zm2.0107-3.0231l-.142-.0852-4.7735-2.7818a.7759.7759 0 0 0-.7854 0L9.409 9.2297V6.8974a.0662.0662 0 0 1 .0284-.0615l4.8303-2.7866a4.4992 4.4992 0 0 1 6.6802 4.66zM8.3065 12.863l-2.02-1.1638a.0804.0804 0 0 1-.038-.0567V6.0742a4.4992 4.4992 0 0 1 7.3757-3.4537l-.142.0805L8.704 5.459a.7948.7948 0 0 0-.3927.6813zm1.0976-2.3654l2.602-1.4998 2.6069 1.4998v2.9994l-2.5974 1.4997-2.6067-1.4997Z" />
    </svg>
  );
}

function PrimaryCTA({ className = "" }: { className?: string }) {
  return (
    <a
      href={APP_STORE}
      className={`inline-flex items-center gap-2 rounded-[10px] bg-foreground px-4 py-2.5 text-sm font-medium text-background transition-colors hover:bg-white ${className}`}
    >
      <AppleMark className="h-[15px] w-[15px]" />
      Download on the App Store
    </a>
  );
}

function SecondaryCTA({ className = "" }: { className?: string }) {
  return (
    <a
      href={GITHUB}
      className={`inline-flex items-center gap-2 rounded-[10px] border border-border px-4 py-2.5 text-sm font-medium text-foreground transition-colors hover:border-border-strong hover:bg-surface ${className}`}
    >
      <GitHubMark className="h-[15px] w-[15px]" />
      View source
    </a>
  );
}

export default function Home() {
  return (
    <>
      <main>
        {/* ── Hero ──────────────────────────────────────────── */}
        <section className="px-6 pt-8 md:pt-12">
          <div className="mx-auto max-w-6xl">
            <Link
              href="/"
              aria-label="Snapwell home"
              className="rise inline-flex items-center gap-2.5"
              style={{ "--i": 0 } as React.CSSProperties}
            >
              <Image src="/icon.png" alt="" width={64} height={64} className="h-7 w-7" priority />
              <span className="text-[17px] font-semibold tracking-[-0.015em]">Snapwell</span>
            </Link>

            <div className="mt-20 md:mt-28">
              <h1
                className="rise max-w-[13ch] text-[clamp(3.75rem,9.2vw,8rem)] leading-[0.91] font-[550] tracking-[-0.058em] text-balance"
                style={{ "--i": 1 } as React.CSSProperties}
              >
                Everything you save, tagged automatically.
              </h1>

              <div className="rise mt-10 md:mt-12" style={{ "--i": 2 } as React.CSSProperties}>
                <p className="max-w-[44ch] text-[17px] leading-[1.6] tracking-[-0.008em] text-muted md:text-[19px]">
                  AI describes and tags every image and video you save —
                  automatically, in the background. Find anything by what&rsquo;s in
                  it, not what it&rsquo;s called. Native on Mac, iPhone, and iPad.
                </p>
                <div className="mt-7 flex flex-wrap items-center gap-3">
                  <PrimaryCTA />
                  <SecondaryCTA />
                </div>
                <p className="mt-5 text-[13px] leading-relaxed text-muted">
                  Completely free · Open source · macOS 15+ · iOS 17+
                </p>
              </div>
            </div>

            <div
              className="rise relative left-1/2 mt-24 w-[min(1440px,calc(100vw-32px))] -translate-x-1/2 md:mt-32"
              style={{ "--i": 3 } as React.CSSProperties}
            >
              <HeroVideo />
            </div>
          </div>
        </section>

        {/* ── How it works ──────────────────────────────────── */}
        <section className="px-6 pt-24 md:pt-32">
          <div className="mx-auto max-w-6xl">
            <h2 className="t-h2">How it works</h2>

            <div className="mt-12 grid gap-10 border-t border-border pt-10 md:grid-cols-3 md:gap-12">
              {steps.map((step) => (
                <div key={step.title}>
                  <h3 className="t-h3">{step.title}</h3>
                  <p className="t-body mt-2.5 text-muted">{step.body}</p>
                </div>
              ))}
            </div>

          </div>
        </section>

        {/* ── iOS ───────────────────────────────────────────── */}
        <section className="px-6 pt-24 md:pt-32">
          <div className="mx-auto grid max-w-6xl items-center gap-12 lg:grid-cols-[1fr_auto] lg:gap-20">
            <div>
              <h2 className="t-h2">The same library, on your phone</h2>
              <p className="t-body mt-5 text-muted">
                Send images and video to Snapwell straight from the share sheet
                in any app — Safari, Photos, Instagram, anywhere. Everything
                moves over your own iCloud, so whatever you save on your phone
                is already there the next time you open your Mac. Analysis runs
                on iOS too.
              </p>
              <dl className="mt-8 flex flex-col gap-3 text-sm sm:flex-row sm:gap-10">
                <div>
                  <dt className="font-medium">Share extension</dt>
                  <dd className="mt-0.5 text-muted">Save from any app</dd>
                </div>
                <div>
                  <dt className="font-medium">iCloud sync</dt>
                  <dd className="mt-0.5 text-muted">Your account, not ours</dd>
                </div>
                <div>
                  <dt className="font-medium">iOS 17+</dt>
                  <dd className="mt-0.5 text-muted">iPhone and iPad</dd>
                </div>
              </dl>
            </div>

            <Image
              src="/hero/iphone.webp"
              alt="Snapwell on iPhone — the same collected library, synced over iCloud"
              width={742}
              height={1512}
              quality={90}
              // The device is only 742px wide at source. Over-declaring sizes
              // makes Next serve that full width in one hop, so the browser
              // does a single clean downscale instead of resampling twice.
              sizes="(min-width: 1024px) 380px, 300px"
              className="w-[220px] justify-self-start drop-shadow-[0_28px_56px_rgba(0,0,0,0.85)] lg:w-[280px] lg:justify-self-end"
            />
          </div>
        </section>

        {/* ── MCP ───────────────────────────────────────────── */}
        <section className="px-6 pt-24 md:pt-32">
          <div className="mx-auto max-w-6xl">
            <h2 className="t-h2">Use your library in Claude and ChatGPT</h2>
            <p className="t-body mt-5 text-muted">
              Snapwell for Mac has a built-in MCP server. Connect the Claude or
              ChatGPT desktop app, then just ask. It&rsquo;s off until you turn
              it on, and AI apps can&rsquo;t delete anything.
            </p>

            <div className="mt-12 grid gap-10 border-t border-border pt-10 md:grid-cols-3 md:gap-12">
              {requests.map((request) => (
                <div key={request.title}>
                  <h3 className="t-h3">{request.title}</h3>
                  <p className="t-body mt-2.5">&ldquo;{request.prompt}&rdquo;</p>
                  <p className="t-body mt-1.5 text-muted">{request.body}</p>
                </div>
              ))}
            </div>

            <div className="mt-10 flex flex-wrap items-center gap-x-6 gap-y-3 text-sm">
              <span className="inline-flex items-center gap-2 font-medium">
                <ClaudeMark className="h-[18px] w-[18px]" />
                Claude
              </span>
              <span className="inline-flex items-center gap-2 font-medium">
                <ChatGPTMark className="h-[18px] w-[18px]" />
                ChatGPT
              </span>
              <span className="text-muted">
                and other Mac apps that support local MCP servers.{" "}
                <a
                  href={MCP_GUIDE}
                  className="text-foreground underline decoration-border-hover transition-colors hover:decoration-foreground"
                >
                  How to connect
                </a>
              </span>
            </div>
          </div>
        </section>

        {/* ── What people keep in it ────────────────────────── */}
        <section className="px-6 pt-24 md:pt-32">
          <div className="mx-auto max-w-6xl">
            <h2 className="t-h2">What people keep in it</h2>

            <div className="mt-12 grid gap-x-8 gap-y-12 sm:grid-cols-3">
              {library.map((item) => (
                <div key={item.title}>
                  <Image
                    src={item.src}
                    alt={item.alt}
                    width={1200}
                    height={900}
                    quality={90}
                    sizes="(min-width: 640px) 33vw, 100vw"
                    className="aspect-[4/3] w-full rounded-xl border border-border object-cover"
                  />
                  <h3 className="t-h3 mt-4">{item.title}</h3>
                  <p className="t-body mt-1.5 text-muted">{item.body}</p>
                </div>
              ))}
            </div>
          </div>
        </section>

        {/* ── Custody ───────────────────────────────────────── */}
        <section className="px-6 pt-24 md:pt-32">
          <div className="mx-auto max-w-6xl">
            <h2 className="t-h2">Free. No account. No subscription.</h2>
            <p className="t-body mt-5 text-muted">
              Nothing to cancel, and nothing anyone can take away. Use Apple
              Intelligence on-device where supported, bring your own key for
              OpenAI, Claude, Gemini, or OpenRouter, or run Ollama locally on
              your Mac.
            </p>

            <dl className="mt-12 grid gap-x-10 border-t border-border lg:grid-cols-2">
              {facts.map((fact) => (
                <div
                  key={fact.k}
                  className="flex flex-col gap-1 border-b border-border py-5 sm:flex-row sm:gap-6"
                >
                  <dt className="shrink-0 text-sm font-medium sm:w-28">{fact.k}</dt>
                  <dd className="text-sm leading-relaxed text-muted">{fact.v}</dd>
                </div>
              ))}
            </dl>
          </div>
        </section>

        {/* ── Close ─────────────────────────────────────────── */}
        <section className="px-6 pt-24 pb-24 md:pt-32 md:pb-32">
          <div className="mx-auto max-w-6xl border-t border-border pt-16">
            <Image
              src="/icon.png"
              alt=""
              width={160}
              height={160}
              className="h-16 w-16"
            />
            <h2 className="t-h2 mt-6 max-w-[20ch]">
              Start with the images and videos you already have.
            </h2>
            <p className="t-body mt-4 text-muted">
              Import them to Snapwell and AI will do the analysis.
            </p>
            <div className="mt-8 flex flex-wrap items-center gap-3">
              <PrimaryCTA />
              <SecondaryCTA />
            </div>
            <p className="mt-5 text-[13px] text-muted">
              Free, with no account to create.
            </p>
          </div>
        </section>
      </main>

      <footer className="mt-auto border-t border-border px-6 py-8">
        <div className="mx-auto flex max-w-6xl flex-col gap-4 text-[13px] text-muted sm:flex-row sm:items-center sm:justify-between">
          <div className="flex gap-6">
            <Link href="/privacy" className="transition-colors hover:text-foreground">
              Privacy
            </Link>
            <a href={GITHUB} className="transition-colors hover:text-foreground">
              GitHub
            </a>
          </div>
          <span>
            Built by{" "}
            <a
              href="https://gustavscirulis.com"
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
