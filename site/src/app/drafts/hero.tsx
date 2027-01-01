import Image from "next/image";
import { ConfettiCanvas } from "./confetti-canvas";
import { PrimaryCTA, SecondaryCTA } from "./shared";

export function Hero({ label, title, max = "13ch", lead, name = "Snapwell", children }: { label?: React.ReactNode; name?: string; title: React.ReactNode; max?: string; lead: React.ReactNode; children: React.ReactNode }) {
  return (
    <section className="relative px-6 pt-8 md:pt-12">
      {label && <ConfettiCanvas />}
      <div className="mx-auto max-w-6xl">
        <span className="inline-flex items-center gap-2.5">
          <Image src="/icon.png" alt="" width={64} height={64} className="h-7 w-7" />
          <span className="text-[17px] font-semibold tracking-[-0.015em]">{name}</span>
        </span>
        <div className="mt-20 md:mt-28">
          {label && <div className="mb-8 md:mb-10">{label}</div>}
          <h1 className="text-[clamp(3.2rem,9.2vw,8rem)] leading-[0.93] font-[550] tracking-[-0.055em] text-balance" style={{ maxWidth: max }}>{title}</h1>
          <p className="mt-10 max-w-[46ch] text-[17px] leading-[1.6] tracking-[-0.008em] text-muted md:mt-12 md:text-[19px]">{lead}</p>
          <div className="mt-7 flex flex-wrap items-center gap-3"><PrimaryCTA /><SecondaryCTA /></div>
          <p className="mt-5 text-[13px] text-muted">Free · No account · Open source · macOS 15+ · iOS 17+</p>
        </div>
        <div className="relative left-1/2 mt-24 w-[min(1440px,calc(100vw-32px))] -translate-x-1/2 md:mt-32">{children}</div>
      </div>
    </section>
  );
}
