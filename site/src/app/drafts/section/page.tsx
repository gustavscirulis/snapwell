import { HeroVideo } from "../../hero-video";
import { Hero } from "../hero";
import { Close, Facts, Footer, HowItWorks, Keeps, Mcp, Phone } from "../shared";
import { Picker } from "./picker";
import { CanvasVisual, CommentVisual, PageVisual, VideoVisual } from "../visuals";

export default function Section() {
  return (
    <>
      <main>
        <Hero title="Everything you save, tagged automatically." lead="AI describes and tags every image and video you save, in the background. Find anything by what’s in it, not what it’s called. Native on Mac, iPhone, and iPad.">
          <HeroVideo />
        </Hero>
        <HowItWorks />
        <section className="px-6 pt-24 md:pt-32">
          <div className="mx-auto max-w-6xl">
            <h2 className="t-h2">New in Snapwell 2</h2>
            <Picker
              items={[
                { t: "Arrange on a canvas", b: "Move and resize the images in a Space freely.", v: <CanvasVisual key="c" /> },
                { t: "Search inside videos", b: "Describe a moment, and the video opens right there.", v: <VideoVisual key="v" strip={false} /> },
                { t: "Comment on any detail", b: "Find the image again by searching for your words.", v: <CommentVisual key="m" src="/drafts/record-dial.webp" alt="A black dial with a red record button" text="Ticks instead of numbers. Try this for the timer." x={18} y={36} x2={64} y2={66} ratio="aspect-[16/10]" /> },
                { t: "Save whole web pages", b: "One click in Chrome or Dia.", v: <PageVisual key="p" ratio="aspect-[16/10]" /> },
              ]}
            />
            <p className="t-body mt-10 max-w-none text-muted">Also new: related images, similar colors, video chapters, a notice for duplicates, and library backup.</p>
          </div>
        </section>
        <Phone /><Mcp /><Keeps /><Facts /><Close />
      </main>
      <Footer />
    </>
  );
}
