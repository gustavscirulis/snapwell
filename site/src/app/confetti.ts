/**
 * The launch confetti: a burst from the launch label, pulled down by gravity
 * and slowed by air, that lands on the actual letter shapes of the headline.
 * Each piece is a rigid box; the headline is a distance field made from the
 * same glyphs the browser drew. Runs once, then stops when everything rests.
 */
type Piece = {
  x: number; y: number; vx: number; vy: number;
  turn: number; spin: number; // rotation in the plane of the page
  flip: number; flipSpeed: number; // tumbling towards and away from the viewer
  w: number; h: number; color: string;
  delay: number; still: number; rested: number; brushed: number; asleep: boolean; touching: boolean;
};

const COLORS = ["#ffb38a", "#f48fb1", "#b7a6ff", "#8fd0ff", "#ffe08a"];
const GRAVITY = 980;
const STEP = 1 / 240;
const PAD = 16;

/** Exact distance transform (Felzenszwalb), one row or column at a time. */
function squaredDistance(inside: Uint8Array, w: number, h: number, target: number) {
  const far = 1e9, out = new Float32Array(w * h), n = Math.max(w, h);
  const f = new Float32Array(n), v = new Int32Array(n), z = new Float32Array(n + 1);
  for (let i = 0; i < out.length; i++) out[i] = inside[i] === target ? 0 : far;
  const line = (start: number, gap: number, count: number) => {
    for (let q = 0; q < count; q++) f[q] = out[start + q * gap];
    let k = 0;
    v[0] = 0; z[0] = -far; z[1] = far;
    for (let q = 1; q < count; q++) {
      let s = (f[q] + q * q - f[v[k]] - v[k] * v[k]) / (2 * (q - v[k]));
      while (k > 0 && s <= z[k]) { k--; s = (f[q] + q * q - f[v[k]] - v[k] * v[k]) / (2 * (q - v[k])); }
      if (s <= z[k]) { v[0] = q; z[1] = far; k = 0; continue; }
      k++; v[k] = q; z[k] = s; z[k + 1] = far;
    }
    k = 0;
    for (let q = 0; q < count; q++) {
      while (z[k + 1] < q) k++;
      out[start + q * gap] = (q - v[k]) * (q - v[k]) + f[v[k]];
    }
  };
  for (let x = 0; x < w; x++) line(x, w, h);
  for (let y = 0; y < h; y++) line(y * w, 1, w);
  return out;
}

/** Draws the heading’s letters where the browser put them and measures distance to them. */
function letterField(heading: HTMLElement, originX: number, originY: number) {
  const box = heading.getBoundingClientRect(), style = getComputedStyle(heading);
  const w = Math.ceil(box.width) + PAD * 2, h = Math.ceil(box.height) + PAD * 2;
  const mask = document.createElement("canvas");
  mask.width = w; mask.height = h;
  const ctx = mask.getContext("2d", { willReadFrequently: true });
  if (!ctx) return null;
  ctx.font = `${style.fontWeight} ${style.fontSize} ${style.fontFamily}`;
  const ascent = ctx.measureText("H").fontBoundingBoxAscent;
  const walker = document.createTreeWalker(heading, NodeFilter.SHOW_TEXT), range = document.createRange();
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
    const text = node.textContent ?? "";
    for (let i = 0; i < text.length; i++) {
      if (!text[i].trim()) continue;
      range.setStart(node, i); range.setEnd(node, i + 1);
      const r = range.getBoundingClientRect();
      ctx.fillText(text[i], r.left - box.left + PAD, r.top - box.top + PAD + ascent);
    }
  }
  const alpha = ctx.getImageData(0, 0, w, h).data, inside = new Uint8Array(w * h);
  for (let i = 0; i < inside.length; i++) inside[i] = alpha[i * 4 + 3] > 127 ? 1 : 0;
  const toLetter = squaredDistance(inside, w, h, 1), toAir = squaredDistance(inside, w, h, 0);
  const field = new Float32Array(w * h);
  for (let i = 0; i < field.length; i++) field[i] = inside[i] ? 0.5 - Math.sqrt(toAir[i]) : Math.sqrt(toLetter[i]) - 0.5;
  const left = box.left - originX - PAD + 0.5, top = box.top - originY - PAD + 0.5;
  return (x: number, y: number) => {
    const u = x - left, v = y - top, i = Math.floor(u), j = Math.floor(v);
    if (i < 0 || j < 0 || i >= w - 1 || j >= h - 1) return PAD;
    const a = u - i, b = v - j, o = j * w + i;
    return (field[o] * (1 - a) + field[o + 1] * a) * (1 - b) + (field[o + w] * (1 - a) + field[o + w + 1] * a) * b;
  };
}

export function startConfetti(canvas: HTMLCanvasElement) {
  const section = canvas.parentElement;
  const label = section?.querySelector<HTMLElement>("[data-confetti-from]");
  const heading = section?.querySelector("h1");
  const ctx = canvas.getContext("2d");
  if (!section || !label || !heading || !ctx || matchMedia("(prefers-reduced-motion: reduce)").matches) return () => {};

  let frame = 0, last = 0, owed = 0, clock = 0, width = 0, height = 0, stopped = false;
  let distance: ReturnType<typeof letterField> = null;
  let pieces: Piece[] = [];

  const measure = () => {
    const area = section.getBoundingClientRect(), dpr = Math.min(devicePixelRatio || 1, 2);
    width = area.width;
    height = (heading.parentElement ?? heading).getBoundingClientRect().bottom - area.top;
    canvas.width = Math.round(width * dpr); canvas.height = Math.round(height * dpr);
    canvas.style.width = `${width}px`; canvas.style.height = `${height}px`;
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    distance = letterField(heading, area.left, area.top);
  };

  const burst = () => {
    const area = section.getBoundingClientRect(), from = label.getBoundingClientRect();
    const count = width < 640 ? 70 : 130, reach = Math.min(1, width / 1000), scale = width < 640 ? 0.75 : 1;
    // A wide headline needs a wider throw, so some pieces still clear its right end and fall past it.
    const text = document.createRange();
    text.selectNodeContents(heading);
    const spread = Math.max(1, text.getBoundingClientRect().width / 530);
    pieces = Array.from({ length: count }, (_, i) => {
      const side = Math.random();
      // Aimed up and to the right, over the headline.
      const angle = -Math.PI / 2 + (side * 1.5 - 0.22), speed = (420 + Math.random() * 900) * (0.55 + 0.45 * reach);
      return {
        x: from.left - area.left + from.width * (0.08 + 0.84 * side), y: from.top - area.top + 2,
        vx: Math.cos(angle) * speed * (0.5 + 0.9 * reach) * spread, vy: Math.sin(angle) * speed,
        turn: Math.random() * 6.3, spin: (Math.random() - 0.5) * 24,
        flip: Math.random() * 6.3, flipSpeed: 7 + Math.random() * 9,
        w: (6 + Math.random() * 4) * scale, h: (3 + Math.random() * 2.5) * scale, color: COLORS[i % COLORS.length],
        delay: 0.35 + Math.random() * 0.16, still: 0, rested: 0, brushed: 0, asleep: false, touching: false,
      };
    });
  };

  const step = (p: Piece) => {
    // Flat to the fall, paper catches more air, so it slows, sways, and slides sideways.
    const facing = Math.abs(Math.cos(p.flip)), air = 3.2 + 2.6 * facing;
    p.vy += (GRAVITY - p.vy * air) * STEP;
    p.vx += (-p.vx * air * 0.62 + (p.touching ? 0 : Math.sin(p.flip) * 420)) * STEP;
    p.spin *= 1 - 1.4 * STEP;
    p.x += p.vx * STEP; p.y += p.vy * STEP; p.turn += p.spin * STEP;
    if (p.touching) {
      // Once it lies on a letter it stops tumbling and settles face on.
      const flat = Math.round(p.flip / Math.PI) * Math.PI;
      p.flip += (flat - p.flip) * 10 * STEP;
    } else p.flip += p.flipSpeed * STEP;
    p.touching = false;
    if (!distance || distance(p.x, p.y) > 8) return;

    const c = Math.cos(p.turn), s = Math.sin(p.turn), inertia = (p.w * p.w + p.h * p.h) / 12;
    for (let i = 0; i < 4; i++) {
      const a = (i & 1 ? 0.5 : -0.5) * p.w, b = (i & 2 ? 0.5 : -0.5) * p.h;
      const rx = a * c - b * s, ry = a * s + b * c, px = p.x + rx, py = p.y + ry, d = distance(px, py);
      if (d >= 0) continue;
      let nx = distance(px + 1, py) - distance(px - 1, py), ny = distance(px, py + 1) - distance(px, py - 1);
      const size = Math.hypot(nx, ny);
      if (size < 1e-4) { nx = 0; ny = -1; } else { nx /= size; ny /= size; }
      p.touching = true;
      p.x -= nx * d * 0.5; p.y -= ny * d * 0.5;
      const ux = p.vx - p.spin * ry, uy = p.vy + p.spin * rx, into = ux * nx + uy * ny;
      if (into >= 0) continue;
      const rn = rx * ny - ry * nx, bounce = into < -60 ? 0.28 : 0;
      const push = (-(1 + bounce) * into) / (1 + (rn * rn) / inertia);
      const tx = -ny, ty = nx, rt = rx * ty - ry * tx;
      const grip = Math.max(-0.45 * push, Math.min(0.45 * push, -(ux * tx + uy * ty) / (1 + (rt * rt) / inertia)));
      p.vx += nx * push + tx * grip; p.vy += ny * push + ty * grip;
      p.spin += (rn * push + rt * grip) / inertia;
    }
    if (p.touching) p.spin *= 1 - 5 * STEP;
  };

  /** Pieces push each other apart, so they pile up instead of overlapping. */
  const collide = () => {
    for (let i = 0; i < pieces.length; i++) {
      const p = pieces[i];
      if (clock < p.delay + 0.5) continue;
      for (let j = i + 1; j < pieces.length; j++) {
        const q = pieces[j];
        if (p.asleep && q.asleep) continue;
        const dx = q.x - p.x, dy = q.y - p.y, room = (p.w + p.h + q.w + q.h) / 4.6;
        if (dx > room || dx < -room || dy > room || dy < -room) continue;
        const d = Math.hypot(dx, dy);
        if (d >= room || d < 0.01 || clock < q.delay + 0.5) continue;
        const nx = dx / d, ny = dy / d, a = p.asleep ? 0 : 1, b = q.asleep ? 0 : 1, share = 1 / (a + b), gap = (room - d) * 0.3;
        p.x -= nx * gap * a * share; p.y -= ny * gap * a * share; q.x += nx * gap * b * share; q.y += ny * gap * b * share;
        const into = (q.vx - p.vx) * nx + (q.vy - p.vy) * ny;
        if (into < 0) {
          p.vx += nx * into * a * share; p.vy += ny * into * a * share; q.vx -= nx * into * b * share; q.vy -= ny * into * b * share;
        }
        if (p.touching || p.asleep) q.touching = true;
        if (q.touching || q.asleep) p.touching = true;
      }
    }
  };

  const draw = () => {
    ctx.clearRect(0, 0, width, height);
    for (const p of pieces) {
      if (clock < p.delay) continue;
      const face = Math.cos(p.flip);
      ctx.save();
      // Pieces that miss the letters fade before the end of the text.
      ctx.globalAlpha = Math.max(0, Math.min(1, (height - p.y) / 140));
      ctx.translate(p.x, p.y); ctx.rotate(p.turn);
      ctx.scale(1, Math.max(0.14, Math.abs(face)));
      ctx.fillStyle = p.color; ctx.fillRect(-p.w / 2, -p.h / 2, p.w, p.h);
      if (face < 0) { ctx.fillStyle = "rgb(0 0 0 / 0.22)"; ctx.fillRect(-p.w / 2, -p.h / 2, p.w, p.h); }
      ctx.restore();
    }
  };

  const tick = (now: number) => {
    owed = Math.min(owed + (now - (last || now)) / 1000, 0.05);
    last = now;
    while (owed >= STEP) {
      owed -= STEP; clock += STEP;
      for (const p of pieces) if (!p.asleep && clock >= p.delay) step(p);
      collide();
      for (const p of pieces) {
        if (p.asleep || clock < p.delay) continue;
        const slow = p.touching && Math.hypot(p.vx, p.vy) < 14 && Math.abs(p.spin) < 2.5;
        p.still = slow ? p.still + STEP : Math.max(0, p.still - STEP * 2);
        // A wedged piece can tremble forever; let it lie after a while.
        if (p.touching) p.rested += STEP;
        if (p.still > 0.35 || p.rested > 2.5) { p.asleep = true; p.vx = p.vy = p.spin = 0; }
      }
      pieces = pieces.filter((p) => p.y < height && p.x > -20 && p.x < width + 20);
    }
    draw();
    frame = pieces.some((p) => !p.asleep) ? requestAnimationFrame(tick) : 0;
  };
  const run = () => { if (!frame) { last = 0; frame = requestAnimationFrame(tick); } };

  // The pointer works like a hand passing over the pile: it lifts what it
  // passes, carries it along, and wakes neighbors that lose their support.
  let handX = 0, handY = 0, handTime = 0;
  const brush = (e: PointerEvent) => {
    const area = section.getBoundingClientRect(), x = e.clientX - area.left, y = e.clientY - area.top;
    const seconds = (e.timeStamp - handTime) / 1000, fresh = seconds > 0.12;
    const fromX = fresh ? x : handX, fromY = fresh ? y : handY, mx = x - fromX, my = y - fromY;
    handX = x; handY = y; handTime = e.timeStamp;
    if (y > height || !pieces.length) return;
    const limit = (v: number) => Math.max(-700, Math.min(700, v));
    const speedX = fresh ? 0 : limit(mx / Math.max(seconds, 0.004)), speedY = fresh ? 0 : limit(my / Math.max(seconds, 0.004));
    const length = mx * mx + my * my, reach = 34;
    let woke = false;
    for (const p of pieces) {
      if (clock < p.delay + 0.8) continue;
      // Nearest point on the path since the last event, so a fast sweep misses nothing.
      const along = length ? Math.max(0, Math.min(1, ((p.x - fromX) * mx + (p.y - fromY) * my) / length)) : 0;
      const dx = p.x - fromX - mx * along, dy = p.y - fromY - my * along, d = Math.hypot(dx, dy);
      if (d > reach * 1.7) continue;
      if (p.asleep) { p.asleep = false; p.still = p.rested = 0; woke = true; }
      if (d > reach || e.timeStamp - p.brushed < 140) continue;
      const force = (1 - 0.5 * (d / reach) ** 2) * (0.75 + Math.random() * 0.5);
      p.brushed = e.timeStamp; p.still = p.rested = 0;
      p.vx += force * ((dx / (d || 1)) * 150 + speedX * 0.6);
      p.vy += force * ((dy / (d || 1)) * 60 + speedY * 0.4 - 430);
      p.spin += force * (Math.random() - 0.5) * 34;
    }
    if (woke) run();
  };

  // When the headline wraps differently, whatever was resting on it falls again.
  const watcher = new ResizeObserver(() => {
    if (!pieces.length || Math.abs(section.getBoundingClientRect().width - width) < 1) return;
    measure();
    for (const p of pieces) { p.asleep = false; p.still = p.rested = 0; }
    run();
  });
  document.fonts.ready.then(() => {
    if (stopped) return;
    measure(); burst(); watcher.observe(section); run();
    section.addEventListener("pointermove", brush, { passive: true });
    section.addEventListener("pointerdown", brush, { passive: true });
  });
  return () => { stopped = true; cancelAnimationFrame(frame); watcher.disconnect(); section.removeEventListener("pointermove", brush); section.removeEventListener("pointerdown", brush); };
}
