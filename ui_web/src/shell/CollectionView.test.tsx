import { batch, createSignal } from 'solid-js';
import { render } from '@solidjs/testing-library';
import { describe, expect, it, vi } from 'vitest';
import { CollectionRows } from './CollectionView';

// jsdom lays nothing out; give the scrollport the size the virtualizer reads.
Object.defineProperty(HTMLElement.prototype, 'offsetWidth', { configurable: true, get: () => 400 });
Object.defineProperty(HTMLElement.prototype, 'offsetHeight', { configurable: true, get: () => 560 });
if (typeof window.matchMedia !== 'function') {
  Object.defineProperty(window, 'matchMedia', {
    configurable: true,
    value: () => ({ matches: false, addEventListener() {}, removeEventListener() {} }),
  });
}

const settle = () => new Promise((done) => setTimeout(done, 250));

function mount(count = 1000, keyed = false, pinned = () => -1) {
  let scroller!: HTMLDivElement;
  let built = 0;
  const [items, setItems] = createSignal(Array.from({ length: count }, (_, at) => `Item ${at}`));
  const view = render(() => (
    <div ref={scroller} style={{ height: '560px', overflow: 'auto' }}>
      <CollectionRows items={items()} scrollElement={() => scroller} rowHeight={56}
        itemKey={keyed ? item => item : undefined} keepMountedIndex={pinned()}>
        {(item, index) => {
          built += 1;
          return <button data-row data-at={index()}>{item()}</button>;
        }}
      </CollectionRows>
    </div>
  ));
  const rows = () => [...view.container.querySelectorAll<HTMLElement>('[data-row]')];
  const scrollTo = (top: number) => {
    scroller.scrollTop = top;
    scroller.dispatchEvent(new Event('scroll'));
  };
  return { rows, scrollTo, setItems, built: () => built };
}

describe('CollectionRows', () => {
  it('renders only the rows near the scrollport', () => {
    const { rows } = mount();
    expect(rows().length).toBeGreaterThan(9);
    expect(rows().length).toBeLessThan(30);
    expect(rows()[0].textContent).toBe('Item 0');
  });

  it('shows the rows scrolled to without building new ones', async () => {
    const { rows, scrollTo, built } = mount();
    const before = built();
    const nodes = new Set(rows());
    scrollTo(56 * 500);
    await settle();
    expect(rows().some((row) => row.textContent === 'Item 500')).toBe(true);
    expect(rows().every((row) => Number(row.dataset.at) > 480 && Number(row.dataset.at) < 530)).toBe(true);
    // The same elements, showing other items: a few more at most, because the
    // middle of a list has rows on both sides of the window.
    expect(rows().filter((row) => nodes.has(row)).length).toBe(nodes.size);
    expect(built() - before).toBeLessThanOrEqual(8);
  });

  it('is in list order in the document once the list is at rest', async () => {
    const { rows, scrollTo } = mount();
    scrollTo(56 * 3);
    scrollTo(56 * 40);
    scrollTo(56 * 37);
    await settle();
    const order = rows().map((row) => Number(row.dataset.at));
    expect(order).toEqual([...order].sort((a, b) => a - b));
  });

  it('does not carry focus to the item that takes over a slot', async () => {
    const { rows, scrollTo } = mount();
    rows()[0].focus();
    expect(document.activeElement).toBe(rows()[0]);
    scrollTo(56 * 500);
    await settle();
    expect(document.activeElement).toBe(document.body);
  });

  it('follows the list when it changes behind a mounted row', () => {
    const { rows, setItems } = mount(3);
    setItems(['New first', 'Item 0', 'Item 1', 'Item 2']);
    expect(rows().map((row) => row.textContent)).toEqual(['New first', 'Item 0', 'Item 1', 'Item 2']);
    setItems(['New first']);
    expect(rows().map((row) => row.textContent)).toEqual(['New first']);
  });

  it('keeps an edited occurrence mounted and focused across scrolling and reordering', async () => {
    const [pinned, setPinned] = createSignal(5);
    const { rows, setItems, scrollTo } = mount(1000, true, pinned);
    const edited = rows().find(row => row.textContent === 'Item 5')!;
    edited.focus();
    scrollTo(56 * 500);
    await settle();
    expect(edited.isConnected).toBe(true);
    expect(edited.textContent).toBe('Item 5');
    expect(document.activeElement).toBe(edited);
    batch(() => {
      setPinned(6);
      setItems(['Inserted', ...Array.from({ length: 1000 }, (_, index) => `Item ${index}`)]);
    });
    await settle();
    expect(rows().find(row => row.textContent === 'Item 5')).toBe(edited);
    expect(document.activeElement).toBe(edited);
  });

  it('keeps occurrence identity and focus when reordering without changing the count', async () => {
    const { rows, setItems } = mount(3, true);
    const focused = rows()[1];
    focused.focus();
    setItems(['Item 1', 'Item 2', 'Item 0']);
    await settle();
    expect(rows()[0]).toBe(focused);
    expect(document.activeElement).toBe(focused);
    expect(rows().map(row => row.textContent)).toEqual(['Item 1', 'Item 2', 'Item 0']);
  });

  it('keeps slots mounted in the DOM without removing nodes while actively scrolling', async () => {
    let scroller!: HTMLDivElement;
    const items = Array.from({ length: 1000 }, (_, at) => `Item ${at}`);
    const view = render(() => (
      <div ref={scroller} style={{ height: '560px', overflow: 'auto' }}>
        <CollectionRows items={items} scrollElement={() => scroller} rowHeight={56}>
          {(item, index) => <button data-row data-at={index()}>{item()}</button>}
        </CollectionRows>
      </div>
    ));
    const canvas = view.container.querySelector('[data-collection-rows]')!;
    // First move into the middle so upper + lower overscan slots exist.
    scroller.scrollTop = 56 * 200;
    scroller.dispatchEvent(new Event('scroll'));
    await settle();

    let removedWhileMoving = 0;
    const observer = new MutationObserver((records) => {
      for (const record of records) removedWhileMoving += record.removedNodes.length;
    });
    observer.observe(canvas, { childList: true });

    // Scroll back to the top (shrinking wanted rows) and mid-list again while moving.
    scroller.scrollTop = 0;
    scroller.dispatchEvent(new Event('scroll'));
    scroller.scrollTop = 56 * 400;
    scroller.dispatchEvent(new Event('scroll'));
    scroller.scrollTop = 56 * 12;
    scroller.dispatchEvent(new Event('scroll'));
    expect(removedWhileMoving).toBe(0);
    observer.disconnect();
    await settle();
  });

  it('measures recycled variable-height slots while scrolling without overlap or missing index warnings', async () => {
    const warnSpy = vi.spyOn(console, 'warn').mockImplementation(() => {});
    const originalRect = HTMLElement.prototype.getBoundingClientRect;
    const rectSpy = vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLElement) {
      if (this.hasAttribute('data-index')) {
        return { top: 0, left: 0, right: 400, bottom: 88, width: 400, height: 88, x: 0, y: 0, toJSON: () => ({}) } as DOMRect;
      }
      return originalRect.call(this);
    });

    try {
      let scroller!: HTMLDivElement;
      const items = Array.from({ length: 200 }, (_, at) => `Episode ${at}`);
      const view = render(() => (
        <div ref={scroller} style={{ height: '560px', overflow: 'auto' }}>
          <CollectionRows items={items} scrollElement={() => scroller} rowHeight={56} measureRows>
            {(item, index) => <div data-row data-at={index()}>{item()}</div>}
          </CollectionRows>
        </div>
      ));
      await Promise.resolve();
      await Promise.resolve();

      const assertNoOverlap = () => {
        const slots = [...view.container.querySelectorAll<HTMLElement>('[data-collection-rows] > [data-index]')]
          .sort((a, b) => Number(a.dataset.index) - Number(b.dataset.index));
        expect(slots.length).toBeGreaterThan(5);
        for (let i = 0; i < slots.length - 1; i += 1) {
          const currIdx = Number(slots[i].dataset.index);
          const nextIdx = Number(slots[i + 1].dataset.index);
          if (nextIdx !== currIdx + 1) continue;
          const currY = parseFloat(slots[i].style.transform.replace('translateY(', ''));
          const nextY = parseFloat(slots[i + 1].style.transform.replace('translateY(', ''));
          expect(nextY - currY).toBeGreaterThanOrEqual(88);
        }
      };

      assertNoOverlap();

      // Scroll in steps while scrolling is still active so recycled slots swap between 88px episodes.
      for (const target of [56 * 15, 56 * 32, 56 * 58, 56 * 85, 56 * 25]) {
        scroller.scrollTop = target;
        scroller.dispatchEvent(new Event('scroll'));
        await Promise.resolve();
        await Promise.resolve();
        assertNoOverlap();
      }

      await settle();
      assertNoOverlap();
      expect(warnSpy.mock.calls.some(([msg]) => String(msg).includes('data-index'))).toBe(false);
    } finally {
      rectSpy.mockRestore();
      warnSpy.mockRestore();
    }
  });

  it('re-measures variable-height rows on width resize, measureRows toggle, and unkeyed item replacement', async () => {
    const originalRO = globalThis.ResizeObserver;
    const originalRect = HTMLElement.prototype.getBoundingClientRect;
    let canvasWidth = 400;
    let measuredHeight = 88;
    const observers: Array<{ cb: ResizeObserverCallback; targets: Set<Element> }> = [];

    globalThis.ResizeObserver = class {
      private record: { cb: ResizeObserverCallback; targets: Set<Element> };
      constructor(cb: ResizeObserverCallback) {
        this.record = { cb, targets: new Set() };
        observers.push(this.record);
      }
      observe(target: Element) { this.record.targets.add(target); }
      unobserve(target: Element) { this.record.targets.delete(target); }
      disconnect() { this.record.targets.clear(); }
    } as unknown as typeof ResizeObserver;

    const widthSpy = vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockImplementation(function (this: HTMLElement) {
      return this.hasAttribute('data-collection-rows') ? canvasWidth : 400;
    });
    const rectSpy = vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLElement) {
      if (this.hasAttribute('data-index')) {
        return { top: 0, left: 0, right: canvasWidth, bottom: measuredHeight, width: canvasWidth, height: measuredHeight, x: 0, y: 0, toJSON: () => ({}) } as DOMRect;
      }
      return originalRect.call(this);
    });

    try {
      let scroller!: HTMLDivElement;
      const [items, setItems] = createSignal(Array.from({ length: 100 }, (_, i) => `A-${i}`));
      const [measureRows, setMeasureRows] = createSignal(true);
      const view = render(() => (
        <div ref={scroller} style={{ height: '560px', overflow: 'auto' }}>
          <CollectionRows items={items()} scrollElement={() => scroller} rowHeight={56} measureRows={measureRows()}>
            {(item) => <div>{item()}</div>}
          </CollectionRows>
        </div>
      ));
      await Promise.resolve();
      await Promise.resolve();

      const gapBetweenFirstTwo = () => {
        const zero = view.container.querySelector<HTMLElement>('[data-index="0"]')!;
        const one = view.container.querySelector<HTMLElement>('[data-index="1"]')!;
        const y0 = parseFloat(zero.style.transform.replace('translateY(', ''));
        const y1 = parseFloat(one.style.transform.replace('translateY(', ''));
        return y1 - y0;
      };

      expect(gapBetweenFirstTwo()).toBe(88);

      // 1. Canvas width narrows so rows wrap taller.
      canvasWidth = 240;
      measuredHeight = 112;
      const canvas = view.container.querySelector('[data-collection-rows]')!;
      for (const obs of observers) {
        if (obs.targets.has(canvas)) obs.cb([{ target: canvas } as ResizeObserverEntry], {} as ResizeObserver);
      }
      await Promise.resolve();
      await Promise.resolve();
      expect(gapBetweenFirstTwo()).toBe(112);

      // 2. Unkeyed items replacement clears stale index-keyed heights.
      measuredHeight = 64;
      setItems(Array.from({ length: 100 }, (_, i) => `B-${i}`));
      await Promise.resolve();
      await Promise.resolve();
      expect(gapBetweenFirstTwo()).toBe(64);

      // 3. Turning measureRows off restores fixed rowHeight.
      setMeasureRows(false);
      await Promise.resolve();
      expect(gapBetweenFirstTwo()).toBe(56);
      expect(view.container.querySelector<HTMLElement>('[data-index="0"]')?.style.height).toBe('56px');
    } finally {
      globalThis.ResizeObserver = originalRO;
      widthSpy.mockRestore();
      rectSpy.mockRestore();
    }
  });

  it('supports threshold bypass and row gaps', () => {
    let scroller!: HTMLDivElement;
    const [items, setItems] = createSignal(['A', 'B', 'C']);
    const view = render(() => (
      <div ref={scroller} style={{ height: '560px', overflow: 'auto' }}>
        <CollectionRows items={items()} scrollElement={() => scroller} rowHeight={56} gap={8} threshold={5}>
          {(item) => <div data-row>{item()}</div>}
        </CollectionRows>
      </div>
    ));

    expect(view.container.querySelector('[data-collection-rows]')).toBeNull();
    expect(view.container.querySelectorAll('[data-row]')).toHaveLength(3);

    setItems(Array.from({ length: 10 }, (_, i) => `Row ${i}`));
    const canvas = view.container.querySelector<HTMLElement>('[data-collection-rows]')!;
    expect(canvas).not.toBeNull();
    expect(canvas.style.height).toBe(`${10 * 56 + 9 * 8}px`);
    expect(canvas.querySelector<HTMLElement>('[data-index="1"]')?.style.transform).toBe('translateY(64px)');
  });
});
