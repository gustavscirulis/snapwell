"use client";

import { useEffect, useRef } from "react";
import { startConfetti } from "./confetti";

/** Sits over the hero text, behind nothing and blocking nothing. */
export function ConfettiCanvas() {
  const ref = useRef<HTMLCanvasElement>(null);
  useEffect(() => (ref.current ? startConfetti(ref.current) : undefined), []);
  return <canvas ref={ref} aria-hidden data-confetti className="pointer-events-none absolute top-0 left-0 z-10" />;
}
