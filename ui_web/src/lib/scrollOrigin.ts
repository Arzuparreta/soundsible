import { createSignal, onCleanup, onMount, type Accessor } from 'solid-js';

/**
 * The scrollport a bounded collection lives in, and how far down inside it the
 * collection starts.
 *
 * A list under a page header shares the page's scrollport with that header.
 * The virtualizer has to subtract the header from the scroll offset, and the
 * header changes height (artwork arriving, a wrapped title, a resize), so the
 * origin is observed, not read once.
 */
export function createScrollOrigin(
  content: () => HTMLElement | undefined,
  options: { scrollElement?: () => HTMLElement | null; onLayout?: () => void } = {},
): { scroller: Accessor<HTMLElement | null>; origin: Accessor<number> } {
  const [scroller, setScroller] = createSignal<HTMLElement | null>(null);
  const [origin, setOrigin] = createSignal(0);
  onMount(() => {
    const element = content();
    const port = options.scrollElement?.() ?? element?.closest<HTMLElement>('[data-primary-scroll]') ?? null;
    if (!element || !port) return;
    const read = () => {
      if (element !== port) {
        const top = element.getBoundingClientRect().top - port.getBoundingClientRect().top + port.scrollTop;
        setOrigin(Math.max(0, Math.round(top + (parseFloat(getComputedStyle(element).paddingTop) || 0))));
      }
      options.onLayout?.();
    };
    read();
    // After the origin: the virtualizer takes its first sample when it is
    // handed the scrollport.
    setScroller(port);
    const resizeObserver = typeof ResizeObserver === 'undefined' ? undefined : new ResizeObserver(read);
    resizeObserver?.observe(element);
    const observedSiblings = new Set<Element>();
    const syncSiblings = () => {
      const nextSiblings = new Set<Element>();
      // Whatever grows above the collection is an earlier sibling of it or of
      // one of its ancestors inside the scrollport.
      for (let node: HTMLElement | null = element; node && node !== port; node = node.parentElement) {
        for (let before = node.previousElementSibling; before; before = before.previousElementSibling) {
          nextSiblings.add(before);
        }
      }
      for (const prev of observedSiblings) {
        if (!nextSiblings.has(prev)) {
          resizeObserver?.unobserve(prev);
          observedSiblings.delete(prev);
        }
      }
      for (const next of nextSiblings) {
        if (!observedSiblings.has(next)) {
          resizeObserver?.observe(next);
          observedSiblings.add(next);
        }
      }
    };
    syncSiblings();
    let mutationObserver: MutationObserver | undefined;
    if (typeof MutationObserver !== 'undefined' && element !== port) {
      mutationObserver = new MutationObserver(() => {
        syncSiblings();
        read();
      });
      for (let node: HTMLElement | null = element; node && node !== port; node = node.parentElement) {
        if (node.parentElement) mutationObserver.observe(node.parentElement, { childList: true });
      }
    }
    onCleanup(() => {
      resizeObserver?.disconnect();
      mutationObserver?.disconnect();
    });
  });
  return { scroller, origin };
}
