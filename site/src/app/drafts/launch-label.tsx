import styles from "./launch-label.module.css";

/** Snapwell’s Product Hunt page. Switch to the 2.0 launch page once it exists. */
const PRODUCT_HUNT = "https://www.producthunt.com/products/snapwell";

/** One small burst when the page opens: x, y, turn, color, width, height, delay, start. */
const confetti: [number, number, number, string, number, number, number, number][] = [
  [-80, 5, 180, "#ffb38a", 5, 2, 0.01, 6],
  [-130, 3, 135, "#f48fb1", 4, 2, 0.08, 10],
  [-154, -10, 45, "#b7a6ff", 5, 2, 0.15, 13],
  [-137, -12, 120, "#8fd0ff", 5, 2, 0.03, 17],
  [-152, -27, 165, "#ffe08a", 4, 6, 0.05, 20],
  [-82, -21, 105, "#ffb38a", 5, 3, 0.01, 24],
  [-115, -49, 255, "#f48fb1", 5, 2, 0.15, 27],
  [-109, -52, 240, "#b7a6ff", 4, 3, 0.07, 31],
  [-71, -39, 105, "#8fd0ff", 5, 3, 0.13, 34],
  [-39, -26, 300, "#ffe08a", 5, 6, 0.09, 38],
  [-35, -42, 315, "#ffb38a", 4, 2, 0.07, 41],
  [-36, -56, 120, "#f48fb1", 4, 3, 0.07, 45],
  [-7, -58, 90, "#b7a6ff", 5, 2, 0.13, 48],
  [11, -41, 270, "#8fd0ff", 6, 2, 0.02, 52],
  [29, -40, 0, "#ffe08a", 4, 3, 0.11, 55],
  [70, -66, 345, "#ffb38a", 6, 3, 0.0, 59],
  [72, -67, 300, "#f48fb1", 5, 6, 0.11, 62],
  [67, -50, 210, "#b7a6ff", 5, 2, 0.04, 66],
  [59, -26, 270, "#8fd0ff", 4, 3, 0.01, 69],
  [111, -45, 165, "#ffe08a", 5, 6, 0.02, 73],
  [103, -22, 90, "#ffb38a", 4, 2, 0.01, 76],
  [125, -21, 60, "#f48fb1", 6, 2, 0.09, 80],
  [100, -13, 15, "#b7a6ff", 4, 6, 0.05, 83],
  [141, -4, 90, "#8fd0ff", 5, 2, 0.04, 87],
  [73, -2, 195, "#ffe08a", 5, 2, 0.1, 90],
  [93, 3, 90, "#ffb38a", 4, 2, 0.04, 94],
];

export function LaunchLabel() {
  return (
    <div className="flex flex-wrap items-center gap-x-3 gap-y-3">
      <span className={styles.label}>
        <span aria-hidden className={styles.burst}>
          {confetti.map(([x, y, turn, color, w, h, delay, left]) => (
            <i key={`${x},${y}`} style={{ "--x": `${x}px`, "--y": `${y}px`, "--turn": `${turn}deg`, background: color, width: w, height: h, left: `${left}%`, animationDelay: `${0.45 + delay}s` } as React.CSSProperties} />
          ))}
        </span>
        <span className={styles.text}>Introducing Snapwell 2</span>
      </span>
      <a href={PRODUCT_HUNT} className={styles.hunt}>
        <svg viewBox="0 0 20 20" aria-hidden className="h-5 w-5"><circle cx="10" cy="10" r="10" fill="#ff6154" /><path fill="#fff" d="M7 5.5h4a3.25 3.25 0 0 1 0 6.5H9v2.5H7v-9Zm2 2v2.5h2a1.25 1.25 0 0 0 0-2.5H9Z" /></svg>
        Upvote on Product Hunt
        <svg viewBox="0 0 10 8" aria-hidden className="h-2 w-2.5" fill="currentColor"><path d="M5 0.5 9.5 7.5H0.5Z" /></svg>
      </a>
    </div>
  );
}

/** Goes inside the heading of a feature that is new in Snapwell 2. */
export function NewTag() {
  return <>{" "}<span className={styles.tag}>New</span></>;
}
