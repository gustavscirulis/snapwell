import Image from "next/image";
import { HeroVideo } from "../hero-video";
import { Hero } from "../hero";
import { LaunchLabel, NewTag } from "../launch-label";
import { Close, Footer, Mcp } from "../shared";
import { Caption } from "../visuals";

const basics = [
  ["Collect anything", "Drag, paste, or share in screenshots, photos, GIFs, and videos, without cluttering your photo library."],
  ["AI describes and tags it", "Every item gets a description and tags in the background. You never have to file anything."],
  ["Find it by describing it", "Search for an object, a layout, or a mood, even when you forgot where you saw it."],
];

/** Useful to know for someone new to Snapwell; none of these are new in version 2. */
const essentials = [
  ["Bring your own AI key", "Connect OpenAI, Claude, or Gemini, or run AI locally with Apple Intelligence or Ollama."],
  ["Custom AI instructions", "Tell AI what to note about each image, such as the typeface, the layout, or the mood."],
  ["Spaces", "Group images into collections, such as App design or Posters. An image can be in more than one."],
  ["Private", "No account and no tracking. Your library is stored on your devices and in your own iCloud."],
];

/** A piece of a real screenshot, for the mixed grid. */
function Detail({ src, alt, className = "object-bottom" }: { src: string; alt: string; className?: string }) {
  return <Image src={src} alt={alt} width={1280} height={960} quality={90} sizes="(min-width: 768px) 1280px, 100vw" className={`aspect-[4/3] w-full rounded-xl object-cover ${className}`} />;
}

function Feature({ title, children }: { title: string; children: React.ReactNode }) {
  return (
    <section className="px-6 pt-24 md:pt-32">
      <div className="mx-auto max-w-6xl">
        <h2 className="t-h2">{title}</h2>
        <div className="mt-12">{children}</div>
      </div>
    </section>
  );
}

export default function Launch() {
  return (
    <>
      <main>
        <Hero name="Snapwell" label={<LaunchLabel />} title="Everything you save, organized automatically." lead={<>Your own inspiration library, searchable by what’s in the picture. <span className="inline-block">On Mac, iPhone, and iPad.</span></>}>
          <HeroVideo />
        </Hero>

        <section className="px-6 pt-24 md:pt-32">
          <div className="mx-auto max-w-6xl">
            <div className="grid gap-10 md:grid-cols-3 md:gap-12">
              {basics.map(([t, b]) => <Caption key={t} title={t}>{b}</Caption>)}
            </div>
          </div>
        </section>

        <Feature title="Save it, arrange it, find it again">
          <div className="grid gap-x-8 gap-y-14 md:grid-cols-[1.456fr_1fr]">
            <div className="flex flex-col gap-y-14">
              <div><Image src="/drafts/canvas-card.webp" alt="A canvas in Snapwell for Mac, with posters and type samples arranged freely" width={1920} height={1200} quality={90} sizes="(min-width: 768px) 1280px, 100vw" className="h-auto w-full rounded-xl" /><Caption className="mt-4" title={<>Lay it all out on a canvas<NewTag /></>}>Arrange images side by side, or build a moodboard.</Caption></div>
              <div><Image src="/drafts/related.webp" alt="The Related tab in Snapwell, with a round panel and a plant wall, both made of wooden slats" width={1440} height={1080} quality={90} sizes="(min-width: 768px) 1280px, 100vw" className="aspect-[2.2] w-full rounded-xl object-cover object-top" /><Caption className="mt-4" title={<>Find related images<NewTag /></>}>Open any image to see others with a similar look.</Caption></div>
            </div>
            <div className="flex flex-col">
              {/* Takes the height of the left column, so both end level. */}
              <div className="relative aspect-[3/5] rounded-xl bg-[#17171a] md:aspect-auto md:flex-1"><div className="absolute inset-7 flex justify-center"><Image src="/drafts/web-page-full.webp" alt="The whole home page of a furniture maker, from its menu to its footer, saved as one tall image" width={900} height={2651} quality={90} sizes="(min-width: 768px) 320px, 60vw" className="h-full w-auto rounded-[6px]" /></div></div>
              <Caption className="mt-4" title={<>Save full-height web pages with one click<NewTag /></>}>The Chrome extension keeps the whole page and its link.</Caption>
            </div>
          </div>
          <div className="mt-14 grid gap-x-8 gap-y-14 md:grid-cols-3">
            <div><div className="flex aspect-[4/3] items-center justify-center rounded-xl bg-[#17171a]"><Image src="/drafts/video-lake.jpg" alt="A video of a mountain lake in Snapwell, open at the chapter called Moon over the lake" width={1812} height={1358} quality={90} sizes="(min-width: 768px) 1280px, 100vw" className="h-auto w-[88%] rounded-[8px]" /></div><Caption className="mt-4" title={<>Search inside videos<NewTag /></>}>Describe a moment, and the video opens right there.</Caption></div>
            <div><Detail src="/drafts/comment.webp" alt="A comment pinned to the shadow of a maple tree on a white wall" /><Caption className="mt-4" title={<>Comment on details, find them later<NewTag /></>}>Pin a note to an image, then search your notes.</Caption></div>
            <div>
              <div className="relative aspect-[4/3] overflow-hidden rounded-xl bg-[#17171a]">
                <Image src="/drafts/s-iphone.webp" alt="A Space called Mobile apps in Snapwell on iPhone, with app designs in a grid" width={742} height={1512} quality={90} sizes="742px" className="absolute left-[22%] top-[8%] w-[56%]" />
              </div>
              <Caption className="mt-4" title="The same app on iPhone and iPad">Search, arrange, and comment, synced by iCloud.</Caption>
            </div>
          </div>
        </Feature>

        <Mcp tag={<NewTag />} />

        <section className="px-6 pt-24 md:pt-32">
          <div className="mx-auto grid max-w-6xl gap-x-10 gap-y-10 border-t border-border pt-12 sm:grid-cols-2 lg:grid-cols-4">
            {essentials.map(([t, b]) => <Caption key={t} title={t}>{b}</Caption>)}
          </div>
        </section>

        <Close />
      </main>
      <Footer />
    </>
  );
}
