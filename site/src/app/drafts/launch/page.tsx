import Image from "next/image";
import { HeroVideo } from "../../hero-video";
import { Hero } from "../hero";
import { Close, Facts, Footer, Mcp, Phone } from "../shared";
import { CanvasVisual, Caption, ColorsVisual, CommentVisual, VideoVisual } from "../visuals";

const basics = [
  ["Collect anything", "Screenshots, photos, GIFs, videos, and whole web pages. Drag in, paste, or share from any app."],
  ["AI describes and tags it", "Every item gets a description and tags in the background. You never have to file anything."],
  ["Find it by describing it", "Search for an object, a layout, a mood, or a moment in a video."],
];

function Feature({ title, body, children }: { title: string; body?: string; children: React.ReactNode }) {
  return (
    <section className="px-6 pt-24 md:pt-32">
      <div className="mx-auto max-w-6xl">
        <h2 className="t-h2">{title}</h2>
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
        <Hero name="Snapwell 2" title="Everything you save, tagged automatically." lead={<><span className="text-foreground">Introducing Snapwell 2.</span> AI describes and tags every image and video you save, so you can find it by what’s in it. Now you can search inside videos and lay it all out on a canvas, too. Native on Mac, iPhone, and iPad.</>}>
          <HeroVideo />
        </Hero>

        <section className="px-6 pt-24 md:pt-32">
          <div className="mx-auto max-w-6xl">
            <div className="grid gap-10 md:grid-cols-3 md:gap-12">
              {basics.map(([t, b]) => <Caption key={t} title={t}>{b}</Caption>)}
            </div>
          </div>
        </section>

        <Feature title="Lay it all out on a canvas" body="Turn a Space into a canvas, then move and resize its images freely. The same layout is on your Mac and your iPhone.">
          <CanvasVisual />
        </Feature>

        <Feature title="Save web pages from top to bottom" body="One click in Chrome or Dia saves the full height of any page, together with its link.">
          <Image src="/drafts/web-pages.webp" alt="Snapwell for Mac with a grid of full-height web pages" width={2560} height={1600} quality={90} sizes="2560px" className="w-full rounded-xl shadow-[0_36px_72px_-16px_rgba(0,0,0,0.9)]" />
        </Feature>

        <Feature title="Search inside videos" body="Describe a moment, and the video opens right there. Chapters let you jump between the rest.">
          <VideoVisual strip={false} />
        </Feature>

        <Feature title="More from everything you save">
          <div className="grid gap-x-8 gap-y-12 md:grid-cols-2">
            <div><CommentVisual /><Caption className="mt-4" title="Comment on any detail">Pin a note to part of an image, then find it by searching for your words.</Caption></div>
            <div><ColorsVisual /><Caption className="mt-4" title="Explore by color">Copy an image&rsquo;s main colors, or find others that share them.</Caption></div>
          </div>
        </Feature>

        <Phone /><Mcp /><Facts /><Close />
      </main>
      <Footer />
    </>
  );
}
