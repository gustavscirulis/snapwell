"use client";
import { useState } from "react";

export function Picker({ items }: { items: { t: string; b: string; v: React.ReactNode }[] }) {
  const [on, setOn] = useState(0);
  return (
    <div className="mt-12 grid items-start gap-8 lg:grid-cols-[280px_1fr] lg:gap-12">
      <div className="border-t border-border">
        {items.map((i, n) => (
          <div key={i.t} className="border-b border-border">
            <button type="button" aria-expanded={n === on} onClick={() => setOn(n)} className={`w-full cursor-pointer py-4 text-left transition-colors ${n === on ? "" : "text-muted hover:text-foreground"}`}>
              <span className="t-h3 block">{i.t}</span>
              {n === on && <span className="mt-1 block text-[15px] leading-relaxed text-muted">{i.b}</span>}
            </button>
            {n === on && <div className="pb-6 lg:hidden">{i.v}</div>}
          </div>
        ))}
      </div>
      <div className="hidden lg:block">{items[on].v}</div>
    </div>
  );
}
