import Image from "next/image";
import { Hero } from "./hero";
import { NewTag } from "./launch-label";
import { McpVisual } from "./mcp-visual";
import { Caption, Close, Footer } from "./page-parts";

const basics = [
  {
    title: "Collect anything",
    body: "Drag, paste, or share in screenshots, photos, GIFs, and videos, without cluttering your photo library.",
  },
  {
    title: "AI describes and tags it",
    body: "Every item gets a description and tags in the background. You never have to file anything.",
  },
  {
    title: "Find it by describing it",
    body: "Search for an object, a layout, or a mood, even when you forgot where you saw it.",
  },
];

/** Useful to know for someone new to Snapwell. None of these are new in version 2. */
const essentials = [
  {
    title: "Bring your own AI key",
    body: "Connect OpenAI, Claude, or Gemini, or run AI locally with Apple Intelligence or Ollama.",
  },
  {
    title: "Custom AI instructions",
    body: "Tell AI what to note about each image, such as the typeface, the layout, or the mood.",
  },
  {
    title: "Spaces",
    body: "Group images into collections, such as App design or Posters. An image can be in more than one.",
  },
  {
    title: "Private",
    body: "No account and no tracking. Your library is stored on your devices and in your own iCloud.",
  },
];

// The screenshots carry small interface text. Declaring more than the displayed
// width makes Next serve the full source, so the browser downscales only once.
const FULL_SOURCE = "(min-width: 768px) 1280px, 100vw";

export default function Home() {
  return (
    <>
      <main>
        <Hero />

        {/* ── How it works ──────────────────────────────────── */}
        <section className="px-6 pt-24 md:pt-32">
          <div className="mx-auto grid max-w-6xl gap-10 md:grid-cols-3 md:gap-12">
            {basics.map((item) => (
              <Caption key={item.title} title={item.title}>{item.body}</Caption>
            ))}
          </div>
        </section>

        {/* ── Features ──────────────────────────────────────── */}
        <section className="px-6 pt-24 md:pt-32">
          <div className="mx-auto max-w-6xl">
            <h2 className="t-h2">Save it, arrange it, find it again</h2>

            <div className="mt-12 grid gap-x-8 gap-y-14 md:grid-cols-[1.456fr_1fr]">
              <div className="flex flex-col gap-y-14">
                <div>
                  <Image
                    src="/landing/canvas.webp"
                    alt="A canvas in Snapwell for Mac, with posters and type samples arranged freely"
                    width={1920}
                    height={1200}
                    quality={90}
                    sizes={FULL_SOURCE}
                    className="h-auto w-full rounded-xl"
                  />
                  <Caption className="mt-4" title={<>Lay it all out on a canvas<NewTag /></>}>
                    Arrange images side by side, or build a moodboard.
                  </Caption>
                </div>
                <div>
                  <Image
                    src="/landing/related.webp"
                    alt="The Related tab in Snapwell, with a round panel and a plant wall, both made of wooden slats"
                    width={1440}
                    height={1080}
                    quality={90}
                    sizes={FULL_SOURCE}
                    className="aspect-[2.2] w-full rounded-xl object-cover object-top"
                  />
                  <Caption className="mt-4" title={<>Find related images<NewTag /></>}>
                    Open any image to see others with a similar look.
                  </Caption>
                </div>
              </div>

              {/* The tile takes the height of the left column, so both end level. */}
              <div className="flex flex-col">
                <div className="relative aspect-[3/5] rounded-xl bg-[#17171a] md:aspect-auto md:flex-1">
                  <div className="absolute inset-7 flex justify-center">
                    <Image
                      src="/landing/web-page.webp"
                      alt="The whole home page of a furniture maker, from its menu to its footer, saved as one tall image"
                      width={900}
                      height={2651}
                      quality={90}
                      sizes="(min-width: 768px) 320px, 60vw"
                      className="h-full w-auto rounded-[6px]"
                    />
                  </div>
                </div>
                <Caption className="mt-4" title={<>Save full-height web pages with one click<NewTag /></>}>
                  The Chrome extension keeps the whole page and its link.
                </Caption>
              </div>
            </div>

            <div className="mt-14 grid gap-x-8 gap-y-14 md:grid-cols-3">
              <div>
                <div className="flex aspect-[4/3] items-center justify-center rounded-xl bg-[#17171a]">
                  <Image
                    src="/landing/video-search.jpg"
                    alt="A video of a mountain lake in Snapwell, open at the chapter called Moon over the lake"
                    width={1812}
                    height={1358}
                    quality={90}
                    sizes={FULL_SOURCE}
                    className="h-auto w-[88%] rounded-[8px]"
                  />
                </div>
                <Caption className="mt-4" title={<>Search inside videos<NewTag /></>}>
                  Describe a moment, and the video opens right there.
                </Caption>
              </div>
              <div>
                <Image
                  src="/landing/comment.webp"
                  alt="A comment pinned to the shadow of a maple tree on a white wall"
                  width={1340}
                  height={1005}
                  quality={90}
                  sizes={FULL_SOURCE}
                  className="aspect-[4/3] w-full rounded-xl object-cover object-bottom"
                />
                <Caption className="mt-4" title={<>Comment on details, find them later<NewTag /></>}>
                  Pin a note to an image, then search your notes.
                </Caption>
              </div>
              <div>
                <div className="relative aspect-[4/3] overflow-hidden rounded-xl bg-[#17171a]">
                  <Image
                    src="/landing/iphone.webp"
                    alt="A Space called Mobile apps in Snapwell on iPhone, with app designs in a grid"
                    width={742}
                    height={1512}
                    quality={90}
                    sizes="742px"
                    className="absolute top-[8%] left-[22%] w-[56%]"
                  />
                </div>
                <Caption className="mt-4" title="The same app on iPhone and iPad">
                  Search, arrange, and comment, synced by iCloud.
                </Caption>
              </div>
            </div>
          </div>
        </section>

        {/* ── AI apps (MCP) ─────────────────────────────────── */}
        <section className="px-6 pt-24 md:pt-32">
          <div className="mx-auto max-w-6xl">
            <h2 className="t-h2">
              Use your library in Claude, ChatGPT, and{" "}
              <span className="whitespace-nowrap">more<NewTag /></span>
            </h2>
            <p className="t-body mt-5 text-balance text-muted">
              Ask an AI app to find, add, or organize images for you. It connects
              through the MCP server built into Snapwell for Mac.
            </p>

            <McpVisual />
          </div>
        </section>

        {/* ── Good to know ──────────────────────────────────── */}
        <section className="px-6 pt-24 md:pt-32">
          <div className="mx-auto grid max-w-6xl gap-10 border-t border-border pt-12 sm:grid-cols-2 lg:grid-cols-4">
            {essentials.map((item) => (
              <Caption key={item.title} title={item.title}>{item.body}</Caption>
            ))}
          </div>
        </section>

        <Close />
      </main>
      <Footer />
    </>
  );
}
