import { HeroVideo } from "../../hero-video";
import { Hero } from "../hero";
import { Close, Facts, Footer, Mcp, Phone } from "../shared";
import { CanvasVisual, Caption, ColorsVisual, CommentVisual, PageVisual, VideoVisual } from "../visuals";

function Chapter({ title, lead, children }: { title: string; lead: string; children: React.ReactNode }) {
  return (
    <section className="px-6 pt-28 md:pt-44">
      <div className="mx-auto max-w-6xl">
        <h2 className="t-display">{title}</h2>
        <p className="t-lead mt-5 text-muted">{lead}</p>
        <div className="mt-12 md:mt-16">{children}</div>
      </div>
    </section>
  );
}

function Points({ items }: { items: [string, string][] }) {
  return (
    <div className="mt-12 grid gap-8 border-t border-border pt-8 md:grid-cols-3">
      {items.map(([t, b]) => <Caption key={t} title={t}>{b}</Caption>)}
    </div>
  );
}

export default function Story() {
  return (
    <>
      <main>
        <Hero title={<>Save anything. Find it again. Put it to use.</>} max="12ch" lead="Snapwell describes and tags every image and video you save, so your references are there when you need them. Native on Mac, iPhone, and iPad.">
          <HeroVideo />
        </Hero>

        <Chapter title="Save anything" lead="Screenshots, photos, GIFs, videos, and whole web pages. AI describes and tags each one in the background.">
          <PageVisual ratio="aspect-[4/3] md:aspect-[16/9]" />
          <Points items={[
            ["Whole web pages", "Save a page from top to bottom with one click in Chrome or Dia."],
            ["From any app", "Drag in, paste, or share several photos and videos at once from your iPhone."],
            ["No doubles", "Snapwell tells you when something you add is already in your library."],
          ]} />
        </Chapter>

        <Chapter title="Find it again" lead="Search for an object, a layout, a mood, or a moment in a video. You don’t need to remember a name.">
          <VideoVisual />
          <Caption className="mt-5" title="Search inside videos">Describe a moment, and the video opens right there. Chapters let you jump between the rest.</Caption>
          <div className="mt-14 grid gap-x-8 gap-y-14 md:grid-cols-2">
            <div><CommentVisual /><Caption className="mt-4" title="Your own words">Pin a comment to any part of an image, then find it by searching for what you wrote.</Caption></div>
            <div><ColorsVisual /><Caption className="mt-4" title="Subject and color">Open one item to see related ones, or others with similar colors.</Caption></div>
          </div>
        </Chapter>

        <Chapter title="Put it to use" lead="Turn a Space into a canvas. Move and resize images freely until the idea makes sense.">
          <CanvasVisual />
          <Points items={[
            ["Arrange freely", "Put images side by side, overlap them, and make the important ones bigger."],
            ["Tidy Up", "Line up the images in each group you’ve made on your Mac."],
            ["On both devices", "The same layout is on your Mac and your iPhone."],
          ]} />
        </Chapter>

        <Mcp /><Phone /><Facts /><Close />
      </main>
      <Footer />
    </>
  );
}
