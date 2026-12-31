import { HeroVideo } from "../../hero-video";
import { Hero } from "../hero";
import { Close, Facts, Footer, Mcp, Phone } from "../shared";
import { CanvasVisual, Caption, ColorsVisual, CommentVisual, PageVisual, TagsVisual, VideoVisual } from "../visuals";

const basics = [
  ["Collect anything", "Screenshots, photos, GIFs, videos, and whole web pages. Drag in, paste, or share from any app."],
  ["AI describes and tags it", "Every item gets a description and tags in the background. You never have to file anything."],
  ["Find it by describing it", "Search for an object, a layout, a mood, or a moment in a video."],
];

const more = [
  ["Related items", "Open one image, and see what else in your library goes with it."],
  ["Video chapters", "Jump between the parts of a longer clip."],
  ["Duplicate notice", "Know when something you add is already in your library."],
  ["Library backup", "Back up everything to a drive or a folder, without iCloud."],
];

export default function Launch() {
  return (
    <>
      <main>
        <Hero name="Snapwell 2" title="Everything you save, tagged automatically." lead="Snapwell 2 is a library for the images and videos that inspire you. AI describes and tags each one, so you can find it by what’s in it, then lay your ideas out on a canvas. Native on Mac, iPhone, and iPad.">
          <HeroVideo />
        </Hero>

        <section className="px-6 pt-24 md:pt-32">
          <div className="mx-auto max-w-6xl">
            <h2 className="t-h2">You save it. Snapwell does the rest.</h2>
            <div className="mt-12"><TagsVisual /></div>
            <div className="relative mt-10 grid gap-8 md:grid-cols-3 md:gap-12">
              {basics.map(([t, b]) => <Caption key={t} title={t}>{b}</Caption>)}
            </div>
          </div>
        </section>

        <section className="px-6 pt-28 md:pt-44">
          <div className="mx-auto max-w-6xl">
            <h2 className="t-display">Introducing Snapwell 2</h2>
            <p className="t-lead mt-5 text-muted">Lay your references out on a canvas, search inside videos, and keep your thoughts next to the details.</p>
            <div className="mt-12 md:mt-16"><CanvasVisual /></div>
            <Caption className="mt-5" title="Arrange on a canvas">Move and resize the images in a Space freely. The same layout is on your Mac and your iPhone.</Caption>
            <div className="mt-16"><VideoVisual strip={false} /></div>
            <Caption className="mt-5" title="Search inside videos">Describe a moment, and the video opens right there.</Caption>
            <div className="mt-16 grid gap-x-8 gap-y-12 md:grid-cols-3">
              <div><CommentVisual /><Caption className="mt-4" title="Comment on any detail">Pin a note to part of an image, then find it by searching for your words.</Caption></div>
              <div><PageVisual /><Caption className="mt-4" title="Save whole web pages">Capture a page from top to bottom with one click in Chrome or Dia.</Caption></div>
              <div><ColorsVisual /><Caption className="mt-4" title="Explore by color">Copy an image&rsquo;s main colors, or find others that share them.</Caption></div>
            </div>
            <dl className="mt-14 grid gap-8 border-t border-border pt-8 sm:grid-cols-2 lg:grid-cols-4">
              {more.map(([k, v]) => <div key={k}><dt className="t-h3">{k}</dt><dd className="t-body mt-1.5 text-muted">{v}</dd></div>)}
            </dl>
          </div>
        </section>

        <Phone /><Mcp /><Facts /><Close />
      </main>
      <Footer />
    </>
  );
}
