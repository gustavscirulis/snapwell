import Image from "next/image";
import { ConfettiCanvas } from "./confetti-canvas";
import { HeroVideo } from "./hero-video";
import { LaunchLabel } from "./launch-label";
import { PrimaryCTA, SecondaryCTA } from "./page-parts";

export function Hero() {
  return (
    <section className="relative px-6 pt-8 md:pt-12">
      <ConfettiCanvas />
      <div className="mx-auto max-w-6xl">
        <span className="inline-flex items-center gap-2.5">
          <Image src="/icon.png" alt="" width={64} height={64} className="h-7 w-7" preload />
          <span className="text-[17px] font-semibold tracking-[-0.015em]">Snapwell</span>
        </span>

        <div className="mt-20 md:mt-28">
          <div className="mb-8 md:mb-10">
            <LaunchLabel />
          </div>
          <h1 className="max-w-[13ch] text-[clamp(3.2rem,9.2vw,8rem)] leading-[0.93] font-[550] tracking-[-0.055em] text-balance">
            Everything you save, organized automatically.
          </h1>
          <p className="mt-10 max-w-[46ch] text-[17px] leading-[1.6] tracking-[-0.008em] text-muted md:mt-12 md:text-[19px]">
            Your own inspiration library, searchable by what&rsquo;s in the picture.{" "}
            <span className="inline-block">On Mac, iPhone, and iPad.</span>
          </p>
          <div className="mt-7 flex flex-wrap items-center gap-3">
            <PrimaryCTA />
            <SecondaryCTA />
          </div>
          <p className="mt-5 text-[13px] text-muted">Free · No account · Open source</p>
        </div>

        {/* 1259px is the recorded window's real size (2518 Retina pixels), so it is never enlarged. */}
        <div className="relative left-1/2 mt-24 w-[min(1259px,calc(100vw-32px))] -translate-x-1/2 md:mt-32">
          <HeroVideo />
        </div>
      </div>
    </section>
  );
}
