import Image from "next/image";
import { HeroVideo } from "../hero-video";
import { Hero } from "../hero";
import { LaunchLabel, NewTag } from "../launch-label";
import { Close, Facts, Footer, Mcp } from "../shared";
import { Caption } from "../visuals";

const basics = [
  ["Collect anything", "Screenshots, photos, GIFs, videos, and whole web pages. Drag in, paste, or share from any app."],
  ["AI describes and tags it", "Every item gets a description and tags in the background. You never have to file anything."],
  ["Find it by describing it", "Search for an object, a layout, a mood, or a moment in a video."],
];

function Shot({ src, alt }: { src: string; alt: string }) {
  return <Image src={src} alt={alt} width={2560} height={1600} quality={90} sizes="2560px" className="w-full rounded-xl shadow-[0_36px_72px_-16px_rgba(0,0,0,0.9)]" />;
}

/** A piece of a real screenshot, for the two-column section. */
function Detail({ src, alt }: { src: string; alt: string }) {
  return <Image src={src} alt={alt} width={1280} height={960} quality={90} sizes="(min-width: 768px) 1280px, 100vw" className="aspect-[4/3] w-full rounded-xl object-cover object-bottom" />;
}

function Feature({ title, body, isNew, children }: { title: string; body?: string; isNew?: boolean; children: React.ReactNode }) {
  return (
    <section className="px-6 pt-24 md:pt-32">
      <div className="mx-auto max-w-6xl">
        <h2 className="t-h2">{title}{isNew && <NewTag />}</h2>
        {body && <p className="t-body mt-5 text-muted">{body}</p>}
        <div className="mt-12">{children}</div>
      </div>
    </section>
  );
}

export default function Launch() {
  return (
    <>
      <main>
        <Hero name="Snapwell" label={<LaunchLabel />} title="Everything you save, tagged automatically." lead={<>AI describes and tags every image and video you save, so you can find it by what’s in it. Now you can lay it all out on a canvas, save whole web pages, and use your library in Claude and ChatGPT, too. Native on Mac, iPhone, and iPad.</>}>
          <HeroVideo />
        </Hero>

        <section className="px-6 pt-24 md:pt-32">
          <div className="mx-auto max-w-6xl">
            <div className="grid gap-10 md:grid-cols-3 md:gap-12">
              {basics.map(([t, b]) => <Caption key={t} title={t}>{b}</Caption>)}
            </div>
          </div>
        </section>

        <Feature isNew title="Lay it all out on a canvas" body="Turn a Space into a canvas, then move and resize its images freely. The same layout is on your Mac and your iPhone.">
          <Shot src="/drafts/canvas.webp" alt="A Space called Living room in Snapwell for Mac, with photos of rooms and shelves arranged freely on a canvas" />
        </Feature>

        <Mcp tag={<NewTag />} />

        <Feature isNew title="Save web pages from top to bottom" body="One click in Chrome saves the full height of a page, together with its link.">
          <Shot src="/drafts/site-pages.webp" alt="A Space called Web pages in Snapwell for Mac, with full-height captures of the Commercial Type, HAY, Panic, and Cooper Hewitt home pages" />
        </Feature>

        <Feature title="More from everything you save">
          <div className="grid gap-x-8 gap-y-12 md:grid-cols-2">
            <div><Detail src="/drafts/video-lake.jpg" alt="A video of a mountain lake in Snapwell, open at the chapter called Moon over the lake" /><Caption className="mt-4" title={<>Search inside videos<NewTag /></>}>Describe a moment, and the video opens right there.</Caption></div>
            <div><Detail src="/drafts/comment.webp" alt="A comment pinned to the terrace in a photo of a house" /><Caption className="mt-4" title={<>Comment on any detail<NewTag /></>}>Pin a note to part of an image, then find it by searching for your words.</Caption></div>
            <div><Detail src="/drafts/colors.webp" alt="Five colors taken from an image, above other images that share them" /><Caption className="mt-4" title={<>Explore by color<NewTag /></>}>Copy an image&rsquo;s main colors, or find others that share them.</Caption></div>
            <div>
              <div className="flex aspect-[4/3] justify-center overflow-hidden rounded-xl bg-[#17171a] pt-[7%]">
                <Image src="/hero/iphone.webp" alt="Snapwell on iPhone, showing a grid of saved images and videos" width={742} height={1512} quality={90} sizes="742px" className="h-fit w-[52%]" />
              </div>
              <Caption className="mt-4" title="Keep it on your phone, too">Save from the share sheet in any app, and iCloud syncs it to your Mac.</Caption>
            </div>
          </div>
        </Feature>

        <Facts /><Close />
      </main>
      <Footer />
    </>
  );
}
