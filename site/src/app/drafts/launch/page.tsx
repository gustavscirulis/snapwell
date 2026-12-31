import { Hero } from "../hero";
import { Close, Facts, Footer, HowItWorks, Mcp, Phone } from "../shared";
import { CanvasVisual, Caption, ColorsVisual, CommentVisual, PageVisual, RelatedVisual, VideoVisual } from "../visuals";

const more = [
  ["Video chapters", "Longer clips are split into chapters you can jump between."],
  ["Duplicate notice", "Snapwell tells you when something you add is already in your library."],
  ["Library backup", "Back up everything to a drive or a folder, independently of iCloud."],
];

export default function Launch() {
  return (
    <>
      <main>
        <Hero title="Meet Snapwell 2." max="9ch" lead="Your library still tags itself. Now you can arrange it on a canvas, search inside videos, and leave comments on the details worth remembering.">
          <CanvasVisual />
        </Hero>

        <section className="px-6 pt-24 md:pt-32">
          <div className="mx-auto max-w-6xl">
            <h2 className="t-h2">New in Snapwell 2</h2>
            <div className="mt-12 grid gap-x-8 gap-y-14 md:grid-cols-2">
              <div className="md:col-span-2">
                <VideoVisual strip={false} />
                <Caption className="mt-5" title="Search inside videos">Describe a moment, and the video opens right there.</Caption>
              </div>
              <div><CommentVisual /><Caption className="mt-4" title="Comments on any detail">Pin a comment to part of an image, then find the image by searching for your words.</Caption></div>
              <div><PageVisual /><Caption className="mt-4" title="Whole web pages">Save a page from top to bottom with one click in Chrome or Dia.</Caption></div>
              <div><RelatedVisual /><Caption className="mt-4" title="Related images and videos">Open one item, and see what else in your library goes with it.</Caption></div>
              <div><ColorsVisual /><Caption className="mt-4" title="Colors">Copy an image&rsquo;s main colors, or find others that share them.</Caption></div>
            </div>
            <dl className="mt-14 grid gap-8 border-t border-border pt-8 md:grid-cols-3">
              {more.map(([k, v]) => <div key={k}><dt className="t-h3">{k}</dt><dd className="t-body mt-1.5 text-muted">{v}</dd></div>)}
            </dl>
          </div>
        </section>

        <HowItWorks /><Phone /><Mcp /><Facts /><Close />
      </main>
      <Footer />
    </>
  );
}
