import Image from "next/image";

const glass =
  "bg-[#3a3a3e]/70 backdrop-blur-xl shadow-[inset_0_0_0_1px_rgba(255,255,255,0.14),0_8px_24px_rgba(0,0,0,0.4)]";
const winShadow = "shadow-[0_36px_72px_-16px_rgba(0,0,0,0.9)]";

function Lights() {
  return (
    <span className="flex gap-2" aria-hidden>
      {["#ff5f57", "#febc2e", "#28c840"].map((c) => (
        <i key={c} className="h-3 w-3 rounded-full" style={{ background: c }} />
      ))}
    </span>
  );
}

function SearchIcon() {
  return (
    <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" strokeWidth="1.6" strokeLinecap="round" className="h-3.5 w-3.5 shrink-0 text-muted" aria-hidden>
      <circle cx="7" cy="7" r="4.5" />
      <path d="m10.5 10.5 3 3" />
    </svg>
  );
}

function Window({ title, right, children, className = "" }: { title: string; right?: React.ReactNode; children: React.ReactNode; className?: string }) {
  return (
    <div className={`relative overflow-hidden rounded-xl bg-[#161617] text-[13px] ${winShadow} ${className}`}>
      <div className="relative z-20 flex h-14 items-center gap-4 px-4">
        <Lights />
        <span className="truncate text-[14px] font-semibold">{title}</span>
        <span className="ml-auto flex items-center gap-2">{right}</span>
      </div>
      {children}
    </div>
  );
}

/* ── Canvas ─────────────────────────────────────────────────── */
const board = [
  { n: "interior", alt: "Living room with a slatted timber TV wall", x: 22, y: 9, w: 34, r: 4 / 3, t: 0 },
  { n: "slat-shelves", alt: "Oak shelves with ceramics on a slatted panel", x: 60, y: 2, w: 16, r: 2 / 3, t: 0 },
  { n: "plant-shelf", alt: "Staggered shelves full of plants", x: 78.5, y: 30, w: 15.5, r: 427 / 640, t: 2 },
  { n: "round-shelf", alt: "Two shelves on a round slatted panel", x: 5.5, y: 40, w: 19.5, r: 1, t: -3 },
  { n: "dining-room", alt: "Marble dining table with green chairs", x: 52, y: 47, w: 22, r: 1, t: 1.5, lift: true },
];

export function CanvasVisual({ className = "" }: { className?: string }) {
  return (
    <Window
      title="Living room"
      className={className}
      right={
        <>
          <span className={`${glass} hidden rounded-full px-4 py-2 font-medium sm:block`}>Tidy Up</span>
          <span className={`${glass} flex rounded-full p-1`} aria-hidden>
            <span className="grid h-7 w-9 place-items-center text-muted">
              <svg viewBox="0 0 18 18" fill="none" stroke="currentColor" strokeWidth="1.5" className="h-4 w-4">
                <rect x="2" y="2" width="6.2" height="8" rx="1.8" /><rect x="9.8" y="2" width="6.2" height="5" rx="1.8" /><rect x="2" y="11.700" width="6.2" height="4.3" rx="1.8" /><rect x="9.8" y="8.700" width="6.2" height="7.3" rx="1.8" />
              </svg>
            </span>
            <span className="grid h-7 w-9 place-items-center rounded-full bg-white/20">
              <svg viewBox="0 0 18 18" fill="none" stroke="currentColor" strokeWidth="1.5" className="h-4 w-4">
                <rect x="1.8" y="3.6" width="8.6" height="7" rx="1.900" transform="rotate(-7 6 7)" /><path d="M12.200 7.200h2.200c1 0 1.800.8 1.800 1.800v4.200c0 1-.8 1.800-1.800 1.800H8.600c-1 0-1.800-.8-1.800-1.800v-.3" />
              </svg>
            </span>
          </span>
        </>
      }
    >
      <div className="relative -mt-2 aspect-[4/3] sm:aspect-[16/9]">
        <div className="absolute inset-0">
          {board.map((i) => (
            <div
              key={i.n}
              className="absolute"
              style={{ left: `${i.x}%`, top: `${i.y}%`, width: `${i.w}%`, aspectRatio: i.r, transform: `rotate(${i.t}deg)`, zIndex: i.lift ? 10 : 1 }}
            >
              <Image
                src={`/drafts/${i.n}.webp`}
                alt={i.alt}
                fill
                quality={90}
                sizes="1000px"
                className={`rounded-[10px] object-cover ${i.lift ? "shadow-[0_0_0_3px_rgba(255,255,255,0.55),0_30px_60px_rgba(0,0,0,0.75)]" : "shadow-[0_8px_24px_rgba(0,0,0,0.45)]"}`}
              />
              {i.lift && (
                <svg viewBox="0 0 24 24" fill="none" stroke="#fff" strokeWidth="4" strokeLinecap="round" className="absolute -right-2.5 -bottom-2.5 h-7 w-7 drop-shadow" aria-hidden>
                  <path d="M20 6v2A12 12 0 0 1 8 20H6" />
                </svg>
              )}
            </div>
          ))}
        </div>
      </div>
    </Window>
  );
}

/* ── Video moments: a music app walkthrough, drawn in ems ───── */
const cover = "radial-gradient(circle at 68% 30%,#ffd9a0 0 16%,transparent 17%),linear-gradient(160deg,#f3a07c,#c4577a 48%,#3d2a6b)";
const covers = [cover, "linear-gradient(135deg,#1d6f6a,#b7e07a)", "radial-gradient(circle at 50% 100%,#f7f2e6 0 34%,#e2572f 35%)", "linear-gradient(90deg,#22345e 50%,#7f9fe0 50%)"];
type Shot = "albums" | "player" | "lyrics" | "queue";

function MusicScreen({ shot, size }: { shot: Shot; size: string }) {
  const head: Record<Shot, string> = { albums: "Albums", player: "Now Playing", lyrics: "Low Tide", queue: "Up Next" };
  return (
    <div className="relative flex h-[40em] w-[19em] shrink-0 flex-col overflow-hidden rounded-[2.6em] bg-[#141016] p-[1.4em] text-white shadow-[0_0_0_0.35em_#050506,0_0_0_0.42em_#4a4a50,0_2em_4em_rgba(0,0,0,0.5)]" style={{ fontSize: size }} aria-hidden>
      {shot === "lyrics" && <div className="absolute inset-0 opacity-70" style={{ background: "linear-gradient(170deg,#a84d6b,#33245a 60%,#17102a)" }} />}
      <div className="relative flex h-full flex-col">
        <div className="mb-[1.2em] font-semibold"><span className="text-[1.25em]">{head[shot]}</span></div>
        {shot === "albums" && (
          <div className="grid grid-cols-2 gap-[0.9em]">
            {[...covers, covers[2], covers[1]].map((c, i) => (
              <div key={i}><div className="aspect-square rounded-[0.8em]" style={{ background: c }} /><div className="mt-[0.5em] h-[0.45em] w-3/4 rounded-full bg-white/70" /><div className="mt-[0.35em] h-[0.4em] w-1/2 rounded-full bg-white/25" /></div>
            ))}
          </div>
        )}
        {shot === "player" && (
          <>
            <div className="mt-[1.5em] aspect-square rounded-[1.2em]" style={{ background: cover }} />
            <div className="mt-[1.6em] text-[1.3em] font-semibold">Low Tide</div><div className="text-[0.95em] text-white/50">Harbor Lights</div>
            <div className="mt-[1.8em] h-[0.35em] rounded-full bg-white/20"><div className="h-full w-2/5 rounded-full bg-white" /></div>
            <div className="mt-auto mb-[1.8em] flex items-center justify-center gap-[2.2em]">
              <i className="h-[1.2em] w-[1.2em] rounded-full bg-white/40" /><i className="grid h-[4em] w-[4em] place-items-center rounded-full bg-white"><b className="h-[1.3em] w-[1.1em] border-x-[0.35em] border-[#141016]" /></i><i className="h-[1.2em] w-[1.2em] rounded-full bg-white/40" />
            </div>
          </>
        )}
        {shot === "lyrics" && (
          <div className="mt-[1.4em] space-y-[0.75em] leading-[1.2] font-semibold">
            {["The harbor hums", "a slower song", "We let the water", "carry us along", "And every light", "comes in to shore"].map((l, i) => (
              <div key={l} className={i === 2 || i === 3 ? "text-white" : "text-white/35"}><span className="text-[1.75em]">{l}</span></div>
            ))}
          </div>
        )}
        {shot === "queue" && (
          <div className="space-y-[1.1em]">
            {["Low Tide", "Glass Garden", "Orange Room", "Two Blues", "Salt", "Evening Bus", "Paper Sun"].map((l, i) => (
              <div key={l} className="flex items-center gap-[0.9em]"><i className="h-[3em] w-[3em] shrink-0 rounded-[0.6em]" style={{ background: covers[i % 4] }} /><span className={i ? "" : "font-semibold"}>{l}</span><span className="ml-auto text-white/30">≡</span></div>
            ))}
          </div>
        )}
      </div>
    </div>
  );
}

const stage = "bg-[linear-gradient(150deg,#e9d3c8,#c9b4cf)]";
const chapters: { shot: Shot; name: string; len: number }[] = [
  { shot: "albums", name: "Browsing albums", len: 5 },
  { shot: "player", name: "Playing a song", len: 4 },
  { shot: "lyrics", name: "Lyrics open", len: 6 },
  { shot: "queue", name: "Reordering the queue", len: 5 },
];

export function VideoVisual({ className = "", strip = true }: { className?: string; strip?: boolean }) {
  return (
    <Window
      title="Music player"
      className={className}
      right={
        <span className="flex w-[104px] shrink-0 items-center gap-2 rounded-full bg-[#2c2c30] px-3 py-2 shadow-[0_0_0_2px_#2f6fd0] sm:w-[230px]">
          <SearchIcon />
          lyrics
        </span>
      }
    >
      <div className="px-4 pb-5">
        <div className={`relative flex aspect-[4/3] items-start justify-center overflow-hidden rounded-xl pt-[5%] sm:aspect-[16/9] ${stage}`}>
          <MusicScreen shot="lyrics" size="clamp(8.5px,1.15vw,15px)" />
          <div className={`${glass} absolute inset-x-3 bottom-3 mx-auto max-w-[560px] rounded-2xl px-4 py-2.5`}>
            <div className="flex justify-between text-[12px] font-medium"><span>Lyrics open</span><span className="text-white/70">0:09 / 0:20</span></div>
            <div className="relative mt-2 flex h-3 items-center gap-1">
              {chapters.map((c, i) => (
                <i key={c.name} className={`rounded-full ${i < 2 ? "h-1 bg-white" : i === 2 ? "h-1.5 bg-white/45" : "h-1 bg-white/20"}`} style={{ flex: c.len }} />
              ))}
              <b className="absolute left-[45.5%] h-3 w-[5px] rounded-full bg-white" />
            </div>
          </div>
        </div>
        {strip && (
          <div className="mt-4 grid grid-cols-2 gap-3 sm:grid-cols-4">
            {chapters.map((c) => (
              <div key={c.name}>
                <div className={`flex aspect-[16/10] justify-center overflow-hidden rounded-[10px] pt-3 ${stage} ${c.shot === "lyrics" ? "shadow-[0_0_0_2px_#fff]" : ""}`}><MusicScreen shot={c.shot} size="5px" /></div>
                <p className="mt-2 font-medium">{c.name}</p>
              </div>
            ))}
          </div>
        )}
      </div>
    </Window>
  );
}

/* ── Comments ───────────────────────────────────────────────── */
export function CommentVisual({ src = "/library/interior.webp", alt = "Living room with a black slatted TV wall and concealed lighting", text = "Light hidden behind the panel. Do this in the hallway.", x = 25, y = 34, x2 = 71, y2 = 80, ratio = "aspect-[4/3]" }) {
  return (
    <div className={`relative ${ratio} w-full overflow-hidden rounded-xl border border-border`}>
      <Image src={src} alt={alt} fill quality={90} sizes="1200px" className="object-cover" />
      <i className="absolute h-6 w-6 -translate-y-full rounded-[50%_50%_50%_4px] bg-[#0a84ff] shadow-[0_2px_10px_rgba(0,0,0,0.5)]" style={{ left: `${x}%`, top: `${y}%` }} />
      <i className="absolute h-5 w-5 -translate-y-full rounded-[50%_50%_50%_4px] bg-white shadow-[0_2px_10px_rgba(0,0,0,0.5)]" style={{ left: `${x2}%`, top: `${y2}%` }} />
      <p className="absolute w-[min(240px,58%)] rounded-2xl bg-[#26262a]/90 px-4 py-3 text-[14px] leading-snug shadow-[inset_0_0_0_1px_rgba(255,255,255,0.12),0_12px_32px_rgba(0,0,0,0.45)] backdrop-blur-xl" style={{ left: `calc(${x}% + 34px)`, top: `calc(${y}% - 28px)` }}>
        {text}
      </p>
    </div>
  );
}

/* ── Full page capture ──────────────────────────────────────── */
export function PageVisual({ ratio = "aspect-[4/3]" }: { ratio?: string }) {
  return (
    <div className={`relative ${ratio} w-full overflow-hidden rounded-xl border border-border bg-[#e9e9ec] text-[#1f2023]`}>
      <div className="flex h-11 items-center gap-3 bg-white px-4">
        <Lights />
        <span className="ml-1 flex-1 truncate rounded-full bg-[#eef1f5] px-3.5 py-1 text-[12px]">margin.example</span>
        <span className="grid h-8 w-8 place-items-center rounded-full bg-[#e3e6ea]"><Image src="/icon.png" alt="Snapwell extension" width={40} height={40} className="h-5 w-5" /></span>
      </div>
      <div className="absolute inset-x-0 top-11 bottom-0"><Image src="/drafts/page-press.webp" alt="A magazine web page with a large ampersand" fill quality={90} sizes="1200px" className="object-cover object-top" /></div>
      <p className="absolute top-[56px] right-3 rounded-xl bg-[#1c1c1e] px-3.5 py-2.5 text-[13px] font-medium text-white shadow-[0_10px_30px_rgba(0,0,0,0.3)]">Saved to Snapwell</p>
    </div>
  );
}

/* ── Colors ─────────────────────────────────────────────────── */
export function ColorsVisual({ ratio = "aspect-[4/3]" }: { ratio?: string }) {
  const dots = ["#6c5f92", "#95a9cd", "#f7c9a2", "#cfdfe5"];
  return (
    <div className={`${ratio} flex w-full flex-col overflow-hidden rounded-xl bg-[#161617] p-4 text-[13px]`}>
      <div className="relative min-h-0 flex-[1.5]"><Image src="/library/creative.webp" alt="An abstract sphere, slab and disc in warm and cool gradients" fill quality={90} sizes="1200px" className="rounded-[10px] object-cover" /></div>
      <div className="flex items-center justify-between py-3.5">
        <span>Copied #95A9CD</span>
        <span className="flex gap-2.5">{dots.map((d, i) => <i key={d} className={`h-4 w-4 rounded-full ${i === 1 ? "shadow-[0_0_0_2px_#161617,0_0_0_3.5px_#fff]" : ""}`} style={{ background: d }} />)}</span>
      </div>
      <p className="flex gap-4 border-t border-white/10 pt-3 pb-3 font-medium"><span className="text-muted">Related</span><span>Similar colors</span></p>
      <div className="grid min-h-0 flex-1 grid-cols-3 gap-2">
        {[["dusk-waves", "Layered waves under an orange sun"], ["pastel-cards", "Pastel interface cards"], ["blue-poster", "White rings on a blue poster"]].map(([n, a]) => (
          <div key={n} className="relative"><Image src={`/drafts/${n}.webp`} alt={a} fill quality={90} sizes="600px" className="rounded-[8px] object-cover" /></div>
        ))}
      </div>
    </div>
  );
}

/* ── Related ────────────────────────────────────────────────── */
export function RelatedVisual({ ratio = "aspect-[4/3]" }: { ratio?: string }) {
  return (
    <div className={`${ratio} flex w-full flex-col overflow-hidden rounded-xl bg-[#161617] p-4 text-[13px]`}>
      <div className="relative min-h-0 flex-[1.5]"><Image src="/library/ui.webp" alt="A dark focus timer with a white dial" fill quality={90} sizes="1200px" className="rounded-[10px] object-cover" /></div>
      <p className="py-3.5 font-medium">Related</p>
      <div className="grid min-h-0 flex-1 grid-cols-3 gap-2">
        {[["record-dial", "A black dial with a red record button"], ["page-timer", "A focus timer web page"], ["page-orbit", "A dark energy dashboard"]].map(([n, a]) => (
          <div key={n} className="relative"><Image src={`/drafts/${n}.webp`} alt={a} fill quality={90} sizes="600px" className="rounded-[8px] object-cover" /></div>
        ))}
      </div>
    </div>
  );
}

export function Caption({ title, children, className = "" }: { title: string; children: React.ReactNode; className?: string }) {
  return (
    <div className={`relative ${className}`}>
      <h3 className="t-h3">{title}</h3>
      <p className="t-body mt-1.5 max-w-[52ch] text-muted">{children}</p>
    </div>
  );
}

/* ── What AI writes for one item ────────────────────────────── */
export function TagsVisual() {
  return (
    <div className={`grid overflow-hidden rounded-xl bg-[#161617] md:grid-cols-2 ${winShadow}`}>
      <div className="relative aspect-[4/3]"><Image src="/library/ui.webp" alt="A dark focus timer with a white dial" fill quality={90} sizes="1200px" className="object-cover" /></div>
      <div className="flex flex-col justify-center p-6 md:p-10 lg:p-14">
        <h3 className="text-[22px] font-semibold tracking-[-0.02em] md:text-[28px]">Focus Timer</h3>
        <p className="mt-3 text-[15px] leading-relaxed text-[#b9b9c0] md:text-[17px]">A dark timer card with a circular dial of white tick marks, 18:36 remaining in the center and a white Pause button.</p>
        <ul className="mt-6 flex flex-wrap gap-2 text-[13px] font-medium">
          {["Circular Progress", "Dark Interface", "Tick Marks", "Pause Button"].map((t) => <li key={t} className="rounded-full bg-white/10 px-3 py-1.5">{t}</li>)}
        </ul>
      </div>
    </div>
  );
}
