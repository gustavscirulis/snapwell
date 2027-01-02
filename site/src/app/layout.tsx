import type { Metadata } from "next";
import { Geist } from "next/font/google";
import { Analytics } from "@vercel/analytics/next";
import "./globals.css";
import DevTools from "./dev-tools";
import { IntercomWidget } from "./intercom-widget";

const geistSans = Geist({
  variable: "--font-geist-sans",
  subsets: ["latin"],
});

const DIRECTION_CONTRACT = `<!--
THESIS: The category standard for a native Mac app, executed at full craft rather than decorated. It refuses the arrangement it replaces: gold-on-black, italic-serif accents, tracked mono eyebrows, 01/02/03 steps, abstract line-art icons.
OWN-WORLD: Near-black cool ground (#09090B), hairline borders, one typeface (Geist) on a four-step scale. The lavender-grey accent (#B7B2CE), sampled from the app icon, is held back to selection, focus rings and one link — every colour a visitor actually sees comes from the collected work itself. No gradient text, no second hue, no decorative SVG.
STORY: A designer learns Snapwell describes and tags their whole library automatically, sees the real app do it, finds out what else it does in a mixed grid of real screenshots, and downloads.
FIRST VIEWPORT: The Snapwell icon and wordmark, the Snapwell 2 launch label, and a single oversized statement: “Everything you save, organized automatically.” Confetti from the label lands once on its letters. One sentence and both real CTAs sit beneath it in one left-aligned block. After generous separation, the real macOS recording breaks wider than the 1152px document and plays search and the canvas silently on loop. There is no site header.
FORM: Manifesto — selected after a three-direction hero prototype (Manifesto, Film Title, Product Index). The navigation bar was deliberately removed so the product statement and proof asset own the first viewport.
FINISH: unreviewed and undocumented is unfinished; this build ends with the finish review, the verdict, and DESIGN.md
-->`;

const TITLE = "Snapwell: Inspiration library for Mac, iPhone, and iPad";
const DESCRIPTION =
  "Save images and videos, and find them later by what’s in the picture. Snapwell describes and tags everything for you. Free, open source, and no account.";
const PREVIEW = {
  url: "/landing/preview.jpg",
  width: 2400,
  height: 1260,
  alt: "Everything you save, organized automatically. Snapwell on a Mac, showing a grid of saved photos, web pages, and app designs.",
};

export const metadata: Metadata = {
  metadataBase: new URL("https://snapwell.co"),
  title: TITLE,
  description: DESCRIPTION,
  alternates: {
    canonical: "/",
  },
  icons: {
    icon: "/icon.png",
    apple: "/icon.png",
  },
  openGraph: {
    title: TITLE,
    description: DESCRIPTION,
    url: "https://snapwell.co",
    siteName: "Snapwell",
    type: "website",
    images: [PREVIEW],
  },
  twitter: {
    card: "summary_large_image",
    title: TITLE,
    description: DESCRIPTION,
    images: [PREVIEW],
  },
};

export default function RootLayout({
  children,
}: Readonly<{
  children: React.ReactNode;
}>) {
  return (
    <html lang="en" className={`${geistSans.variable} h-full antialiased`}>
      <body className="min-h-full flex flex-col">
        <div hidden dangerouslySetInnerHTML={{ __html: DIRECTION_CONTRACT }} />
        <script
          type="application/ld+json"
          dangerouslySetInnerHTML={{
            __html: JSON.stringify({
              "@context": "https://schema.org",
              "@type": "SoftwareApplication",
              name: "Snapwell",
              url: "https://snapwell.co",
              image: "https://snapwell.co/landing/preview.jpg",
              downloadUrl: "https://apps.apple.com/us/app/snapwell/id6762541353",
              operatingSystem: "macOS 15 or later, iOS 17 or later, iPadOS 17 or later",
              applicationCategory: "MultimediaApplication",
              description: DESCRIPTION,
              offers: {
                "@type": "Offer",
                price: "0",
                priceCurrency: "USD",
              },
            }),
          }}
        />
        {children}
        <Analytics />
        <IntercomWidget />
        <DevTools />
      </body>
    </html>
  );
}
