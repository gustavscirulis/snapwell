import Image from "next/image";
import Link from "next/link";
import { ProductHuntCTA } from "./launch-label";

const APP_STORE = "https://apps.apple.com/us/app/snapwell/id6762541353";
const GITHUB = "https://github.com/gustavscirulis/snapwell";

function AppleMark({ className }: { className?: string }) {
  return (
    <svg viewBox="0 0 384 512" fill="currentColor" aria-hidden className={className}>
      <path d="M318.7 268.7c-.2-36.7 16.4-64.4 50-84.8-18.8-26.9-47.2-41.7-84.7-44.6-35.5-2.8-74.3 20.7-88.5 20.7-15 0-49.4-19.7-76.4-19.7C63.3 141.2 4 184.8 4 273.5q0 39.3 14.4 81.2c12.8 36.7 59 126.7 107.2 125.2 25.2-.6 43-17.9 75.8-17.9 31.8 0 48.3 17.9 76.4 17.9 48.6-.7 90.4-82.5 102.6-119.3-65.2-30.7-61.7-90-61.7-91.9zm-56.6-164.2c27.3-32.4 24.8-61.9 24-72.5-24.1 1.4-52 16.4-67.9 34.9-17.5 19.8-27.8 44.3-25.6 71.9 26.1 2 49.9-11.4 69.5-34.3z" />
    </svg>
  );
}

function GitHubMark({ className }: { className?: string }) {
  return (
    <svg viewBox="0 0 16 16" fill="currentColor" aria-hidden className={className}>
      <path d="M8 0C3.58 0 0 3.58 0 8c0 3.54 2.29 6.53 5.47 7.59.4.07.55-.17.55-.38 0-.19-.01-.82-.01-1.49-2.01.37-2.53-.49-2.69-.94-.09-.23-.48-.94-.82-1.13-.28-.15-.68-.52-.01-.53.63-.01 1.08.58 1.23.82.72 1.21 1.87.87 2.33.66.07-.52.28-.87.51-1.07-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 0 0 .67-.21 2.2.82.64-.18 1.32-.27 2-.27s1.36.09 2 .27c1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.75-3.65 3.95.29.25.54.73.54 1.48 0 1.07-.01 1.93-.01 2.2 0 .21.15.46.55.38A8.01 8.01 0 0 0 16 8c0-4.42-3.58-8-8-8z" />
    </svg>
  );
}

export function PrimaryCTA({ className = "" }: { className?: string }) {
  return (
    <a
      href={APP_STORE}
      className={`inline-flex items-center gap-2 rounded-[10px] bg-foreground px-4 py-2.5 text-sm font-medium text-background transition-colors hover:bg-white ${className}`}
    >
      <AppleMark className="h-[15px] w-[15px]" />
      Download on the App Store
    </a>
  );
}

export function SecondaryCTA({ className = "" }: { className?: string }) {
  return (
    <a
      href={GITHUB}
      className={`inline-flex items-center gap-2 rounded-[10px] border border-border px-4 py-2.5 text-sm font-medium text-foreground transition-colors hover:border-border-strong hover:bg-surface ${className}`}
    >
      <GitHubMark className="h-[15px] w-[15px]" />
      View source
    </a>
  );
}

/** A feature's name and what it does, in two or three lines. */
export function Caption({ title, children, className = "" }: { title: React.ReactNode; children: React.ReactNode; className?: string }) {
  return (
    <div className={className}>
      <h3 className="t-h3">{title}</h3>
      <p className="t-body mt-1.5 max-w-[52ch] text-muted">{children}</p>
    </div>
  );
}

export function Close() {
  return (
    <section className="px-6 pt-24 pb-24 md:pt-32 md:pb-32">
      <div className="mx-auto max-w-6xl border-t border-border pt-16">
        <Image
          src="/icon.png"
          alt=""
          width={160}
          height={160}
          className="h-16 w-16"
        />
        <h2 className="t-h2 mt-6 max-w-[20ch]">
          Find the thing you know you saved.
        </h2>
        <p className="t-body mt-4 text-muted">
          Add your images and videos, and Snapwell makes them searchable.
        </p>
        <div className="mt-8 flex flex-wrap items-center gap-3">
          <PrimaryCTA />
          <ProductHuntCTA />
          <SecondaryCTA />
        </div>
        <p className="mt-5 text-[13px] text-muted">
          Requires macOS 15 or iOS 17, or later.
        </p>
      </div>
    </section>
  );
}

export function Footer() {
  return (
    <footer className="mt-auto border-t border-border px-6 py-8">
      <div className="mx-auto flex max-w-6xl flex-col gap-4 text-[13px] text-muted sm:flex-row sm:items-center sm:justify-between">
        <div className="flex gap-6">
          <Link href="/privacy" className="transition-colors hover:text-foreground">
            Privacy
          </Link>
          <a href={GITHUB} className="transition-colors hover:text-foreground">
            GitHub
          </a>
        </div>
        <span>
          Built by{" "}
          <a
            href="https://gustavscirulis.com"
            className="text-foreground transition-colors hover:text-accent"
          >
            Gustavs Cirulis
          </a>
        </span>
      </div>
    </footer>
  );
}
