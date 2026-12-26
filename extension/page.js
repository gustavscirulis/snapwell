// Runs inside the page, in the extension's isolated world. Prepares the page for capture, scrolls it
// one screen at a time and puts everything back afterwards.
(() => {
  if (globalThis.snapwellCapture) return;

  const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
  // Frames don't fire in a tab that isn't visible, so never wait for one alone.
  const nextFrame = () => Promise.race([
    new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve))), wait(100),
  ]);

  let scroller;
  let isDocument;
  let startPosition;
  let maxHeight;
  const scrollerParents = new Set();
  let undo = [];
  const restyled = new Set();

  function restyle(element, properties) {
    if (restyled.has(element)) return;
    restyled.add(element);
    if (!element.hasAttribute('style')) undo.push(() => element.removeAttribute('style'));
    for (const [name, value] of Object.entries(properties)) {
      const previous = element.style.getPropertyValue(name);
      const priority = element.style.getPropertyPriority(name);
      element.style.setProperty(name, value, 'important');
      undo.push(() => element.style.setProperty(name, previous, priority));
    }
  }

  function* elements(root = document) {
    for (const element of root.querySelectorAll('*')) {
      yield element;
      // Chrome throws for SVG and other elements that aren't HTML.
      const shadow = element instanceof HTMLElement && chrome.dom.openOrClosedShadowRoot(element);
      if (shadow) yield* elements(shadow);
    }
  }

  /** The document, or the largest scrolling area when an app scrolls a panel instead. */
  function findScroller() {
    const root = document.scrollingElement ?? document.documentElement;
    if (root.scrollHeight > innerHeight + 1) return root;
    let best = root;
    let bestArea = innerWidth * innerHeight * 0.3;
    for (const element of elements()) {
      if (element.scrollHeight <= element.clientHeight + 1) continue;
      if (!/auto|scroll|overlay/.test(getComputedStyle(element).overflowY)) continue;
      const area = element.clientWidth * element.clientHeight;
      if (area > bestArea) [best, bestArea] = [element, area];
    }
    return best;
  }

  /** The part of the window that scrolls, in CSS pixels. */
  function viewport() {
    if (isDocument) return { x: 0, y: 0, width: innerWidth, height: innerHeight };
    const box = scroller.getBoundingClientRect();
    const x = Math.max(0, box.left + scroller.clientLeft);
    const y = Math.max(0, box.top + scroller.clientTop);
    return {
      x, y,
      width: Math.min(innerWidth, box.left + scroller.clientLeft + scroller.clientWidth) - x,
      height: Math.min(innerHeight, box.top + scroller.clientTop + scroller.clientHeight) - y,
    };
  }

  const contentHeight = () => Math.min(scroller.scrollHeight, maxHeight);

  /** Pinned elements would otherwise repeat on every screen. */
  function settlePinnedElements(isFirstScreen) {
    for (const element of elements()) {
      if (restyled.has(element) || scrollerParents.has(element)) continue;
      const style = getComputedStyle(element);
      if (style.position === 'sticky') {
        // Relative keeps its place in the layout but stops it from following the scroll.
        restyle(element, { position: 'relative', top: 'auto', bottom: 'auto', transition: 'none' });
      } else if (style.position === 'fixed') {
        const box = element.getBoundingClientRect();
        const coversWindow = box.width >= innerWidth * 0.9 && box.height >= innerHeight * 0.9;
        if (coversWindow && !(Number(style.zIndex) > 0)) continue; // A page background.
        // Navigation stays at the top. Cookie notices and chat buttons are left out.
        if (isFirstScreen && box.top < innerHeight / 2) continue;
        restyle(element, { opacity: '0', transition: 'none', animation: 'none' });
      }
    }
  }

  async function visibleImages(timeout) {
    const pending = [...elements()].filter((element) => {
      if (element.localName !== 'img' || element.complete) return false;
      const box = element.getBoundingClientRect();
      return box.bottom > 0 && box.top < innerHeight && box.width > 0;
    });
    const loaded = pending.map((image) => new Promise((resolve) => {
      image.addEventListener('load', resolve, { once: true });
      image.addEventListener('error', resolve, { once: true });
    }));
    await Promise.race([Promise.all(loaded), wait(timeout)]);
  }

  /** Holds looping motion still, so it lines up where two screens meet. */
  function pauseMotion() {
    for (const animation of document.getAnimations()) {
      if (animation.playState !== 'running' || animation.effect?.getTiming().iterations !== Infinity) continue;
      animation.pause();
      undo.push(() => animation.play());
    }
    for (const element of elements()) {
      if (element.localName !== 'video' || element.paused) continue;
      element.pause();
      undo.push(() => element.play().catch(() => {}));
    }
  }

  globalThis.snapwellCapture = {
    async prepare(limit) {
      document.getElementById('snapwell-toast')?.remove();
      scroller = findScroller();
      isDocument = scroller === document.scrollingElement || scroller === document.documentElement;
      for (let parent = scroller; parent; parent = parent.assignedSlot ?? parent.parentNode ?? parent.host) {
        scrollerParents.add(parent);
      }
      startPosition = [scroller.scrollLeft, scroller.scrollTop];
      maxHeight = limit;
      restyle(scroller, {
        'scroll-behavior': 'auto', 'scroll-snap-type': 'none', 'overflow-anchor': 'none', 'scrollbar-width': 'none',
      });

      // Visit the whole page first, so images that load late and content that fades in are ready.
      const step = Math.max(200, viewport().height * 0.8);
      for (let y = 0; y < contentHeight(); y += step) {
        scroller.scrollTop = y;
        await wait(120);
      }
      await visibleImages(3000);
      scroller.scrollTop = 0;
      await wait(300);
      pauseMotion();
      settlePinnedElements(true);
      await nextFrame();
      return {
        window: { width: innerWidth, height: innerHeight },
        viewport: viewport(),
        isDocument,
        contentHeight: contentHeight(),
        url: location.href,
      };
    },

    /** Scrolls and reports where the page actually stopped. */
    async show(y) {
      scroller.scrollTop = y;
      await nextFrame();
      if (y > 0) settlePinnedElements(false);
      await Promise.all([wait(250), visibleImages(2000)]);
      return { y: scroller.scrollTop, contentHeight: contentHeight() };
    },

    restore() {
      // Before the page's own smooth scrolling is back.
      if (scroller) [scroller.scrollLeft, scroller.scrollTop] = startPosition;
      for (const action of undo.reverse()) action();
      delete globalThis.snapwellCapture;
    },
  };
})();
