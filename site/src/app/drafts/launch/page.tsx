import { HeroVideo } from "../../hero-video";
import { Hero } from "../hero";
import { Close, Facts, Footer, Mcp, Phone } from "../shared";
import { CanvasVisual, Caption, ColorsVisual, CommentVisual, PageVisual, VideoVisual } from "../visuals";

const basics = [
  ["Collect anything", "Screenshots, photos, GIFs, videos, and whole web pages. Drag in, paste, or share from any app."],
  ["AI describes and tags it", "Every item gets a description and tags in the background. You never have to file anything."],
  ["Find it by describing it", "Search for an object, a layout, a mood, or a moment in a video."],
];

const more = [
  ["Related items", "Open one image, and see what else in your library goes with it."],
  ["Duplicate notice", "Know when something you add is already in your library."],
  ["Library backup", "Back up everything to a drive or a folder, without iCloud."],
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
            <h2 className="t-h2">You save it. Snapwell does the rest.</h2>
            <div className="mt-12 grid gap-10 border-t border-border pt-10 md:grid-cols-3 md:gap-12">
              {basics.map(([t, b]) => <Caption key={t} title={t}>{b}</Caption>)}
            </div>
          </div>
        </section>

        <Feature title="Lay it all out on a canvas" body="Turn a Space into a canvas, then move and resize its images freely. The same layout is on your Mac and your iPhone.">
          <CanvasVisual />
        </Feature>

        <Feature title="Search inside videos" body="Describe a moment, and the video opens right there. Chapters let you jump between the rest.">
          <VideoVisual strip={false} />
        </Feature>

        <Feature title="More from everything you save">
          <div className="grid gap-x-8 gap-y-12 md:grid-cols-3">
            <div><CommentVisual /><Caption className="mt-4" title="Comment on any detail">Pin a note to part of an image, then find it by searching for your words.</Caption></div>
            <div><PageVisual /><Caption className="mt-4" title="Save whole web pages">Capture a page from top to bottom with one click in Chrome or Dia.</Caption></div>
            <div><ColorsVisual /><Caption className="mt-4" title="Explore by color">Copy an image&rsquo;s main colors, or find others that share them.</Caption></div>
          </div>
          <dl className="mt-14 grid gap-8 border-t border-border pt-8 md:grid-cols-3 md:gap-12">
            {more.map(([k, v]) => <div key={k}><dt className="t-h3">{k}</dt><dd className="t-body mt-1.5 text-muted">{v}</dd></div>)}
          </dl>
        </Feature>

        <Phone /><Mcp /><Facts /><Close />
      </main>
      <Footer />
    </>
  );
}
