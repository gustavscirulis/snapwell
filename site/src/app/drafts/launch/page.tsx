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

/** Useful to know for someone new to Snapwell; none of these are new in version 2. */
const essentials = [
  ["Bring your own AI key", "Use OpenAI, Claude, Gemini, or OpenRouter with your own key, Apple Intelligence on your device, or Ollama on your Mac."],
  ["Tell AI what to look for", "Add your own guidance, like materials, fonts, or moods, and change it for each Space."],
  ["Spaces for every project", "Keep a kitchen renovation apart from app design. One image can be in several Spaces."],
  ["GIFs and videos play in place", "Point at one in the grid on your Mac to see it move, without opening it."],
  ["Your files stay yours", "Everything you save is an ordinary file on your devices and in your own iCloud."],
  ["Open source, no tracking", "Read the code on GitHub. Snapwell has no analytics and no account."],
];

function Shot({ src, alt }: { src: string; alt: string }) {
  return <Image src={src} alt={alt} width={2560} height={1600} quality={90} sizes="2560px" className="w-full rounded-xl shadow-[0_36px_72px_-16px_rgba(0,0,0,0.9)]" />;
}

/** A piece of a real screenshot, for the mixed grid. */
function Detail({ src, alt, className = "object-bottom" }: { src: string; alt: string; className?: string }) {
  return <Image src={src} alt={alt} width={1280} height={960} quality={90} sizes="(min-width: 768px) 1280px, 100vw" className={`aspect-[4/3] w-full rounded-xl object-cover ${className}`} />;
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

        <Feature title="More from everything you save">
          <div className="grid gap-x-8 gap-y-14 md:grid-cols-12">
            <div className="flex flex-col md:col-span-7">
              <div className="relative aspect-[6/7] overflow-hidden rounded-xl md:aspect-auto md:flex-1">
                <Image src="/drafts/web-pages-tall.webp" alt="A Space called Web pages in Snapwell for Mac, with full-height captures of the Commercial Type and HAY home pages" fill quality={90} sizes="1290px" className="object-cover object-left-top" />
              </div>
              <Caption className="mt-4" title={<>Save web pages from top to bottom<NewTag /></>}>One click in Chrome saves the full height of a page, together with its link.</Caption>
            </div>
            <div className="grid gap-y-14 md:col-span-5">
              <div><Detail src="/drafts/video-lake.jpg" alt="A video of a mountain lake in Snapwell, open at the chapter called Moon over the lake" /><Caption className="mt-4" title={<>Search inside videos<NewTag /></>}>Describe a moment, and the video opens right there.</Caption></div>
              <div><Detail src="/drafts/comment.webp" alt="A comment pinned to the terrace in a photo of a house" /><Caption className="mt-4" title={<>Comment on any detail<NewTag /></>}>Pin a note to part of an image, then search for it.</Caption></div>
            </div>
            <div className="flex flex-col md:col-span-5">
              <div className="relative aspect-[4/3] overflow-hidden rounded-xl bg-[#17171a] md:aspect-auto md:flex-1">
                <Image src="/hero/iphone.webp" alt="Snapwell on iPhone, showing a grid of saved images and videos" width={742} height={1512} quality={90} sizes="742px" className="absolute left-[22%] top-[8%] w-[56%]" />
              </div>
              <Caption className="mt-4" title="Keep it on your phone, too">Save from any app, and iCloud syncs it to your Mac.</Caption>
            </div>
            <div className="md:col-span-7"><Detail src="/drafts/colors.webp" alt="Five colors taken from an image, above other images that share them" className="object-top md:aspect-[16/10]" /><Caption className="mt-4" title={<>Explore by color<NewTag /></>}>Copy an image&rsquo;s main colors, or find others that share them.</Caption></div>
          </div>
          <div className="mt-20 grid gap-x-12 gap-y-10 border-t border-border pt-12 sm:grid-cols-2 md:grid-cols-3">
            {essentials.map(([t, b]) => <Caption key={t} title={t}>{b}</Caption>)}
          </div>
        </Feature>

        <Facts /><Close />
      </main>
      <Footer />
    </>
  );
}
