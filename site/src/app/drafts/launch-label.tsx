import styles from "./launch-label.module.css";

/** Snapwell’s Product Hunt page. Switch to the 2.0 launch page once it exists. */
const PRODUCT_HUNT = "https://www.producthunt.com/products/snapwell";

export function LaunchLabel() {
  return (
    <div className="flex flex-wrap items-center gap-x-3 gap-y-3">
      <span className={styles.label} data-confetti-from>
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
