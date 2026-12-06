import { fireEvent, render } from '@solidjs/testing-library';
import { createSignal, For } from 'solid-js';
import { describe, expect, it, vi } from 'vitest';
import { Rail, railTarget, type CardSpan } from './Rail';

/** `count` cards 172px wide, 16px apart: the Normal browse metrics. */
const cards = (count: number): CardSpan[] =>
  Array.from({ length: count }, (_, index) => ({ start: index * 188, end: index * 188 + 172 }));

describe('railTarget', () => {
  it('makes the card the far edge cuts the first one', () => {
    // A 1000px window shows cards 0–4 whole and cuts card 5 (940–1112).
    expect(railTarget(cards(20), 0, 1000, 'next')).toBe(940);
    expect(railTarget(cards(20), 940, 1000, 'next')).toBe(1880);
  });

  it('makes the card the near edge cuts the last whole one, resting on a card start', () => {
    expect(railTarget(cards(20), 1880, 1000, 'prev')).toBe(940);
    // From the clamped end of ten cards (864), card 4 is cut; the first page shows it whole.
    expect(railTarget(cards(10), 864, 1000, 'prev')).toBe(0);
  });

  it('reads an offset a pixel off a card edge as that edge', () => {
    expect(railTarget(cards(20), 939.4, 1000, 'next')).toBe(1880);
    expect(railTarget(cards(20), 940.6, 1000, 'prev')).toBe(0);
  });
});

function layout(track: HTMLElement, metrics: { scrollLeft: number; scrollWidth: number }) {
  const frame = track.parentElement!;
  frame.getBoundingClientRect = () => ({ left: 0, width: 1000 }) as DOMRect;
  Object.defineProperty(track, 'clientWidth', { configurable: true, value: 1000 });
  Object.defineProperty(track, 'scrollWidth', { configurable: true, value: metrics.scrollWidth });
  track.scrollLeft = metrics.scrollLeft;
  return frame;
}

const shown = (container: HTMLElement) =>
  [...container.querySelectorAll<HTMLElement>('[data-rail-arrow][data-shown]')].map(arrow => arrow.dataset.railArrow);

describe('Rail', () => {
  it('reveals an edge arrow only while a mouse is near that edge and the rail has more that way', () => {
    const { container } = render(() => <Rail><a href="#a">A</a><a href="#b">B</a></Rail>);
    const track = container.querySelector<HTMLElement>('[data-layout="rail"]')!;
    const frame = layout(track, { scrollLeft: 0, scrollWidth: 2000 });

    fireEvent.pointerMove(frame, { clientX: 900, pointerType: 'mouse' });
    expect(shown(container)).toEqual(['next']);
    fireEvent.pointerMove(frame, { clientX: 500, pointerType: 'mouse' });
    expect(shown(container)).toEqual([]);
    // At the start there is nothing behind.
    fireEvent.pointerMove(frame, { clientX: 100, pointerType: 'mouse' });
    expect(shown(container)).toEqual([]);
    track.scrollLeft = 300;
    fireEvent.scroll(track);
    expect(shown(container)).toEqual(['prev']);
    fireEvent.pointerLeave(frame);
    expect(shown(container)).toEqual([]);
    // A finger scrolls the rail itself.
    fireEvent.pointerMove(frame, { clientX: 900, pointerType: 'touch' });
    expect(shown(container)).toEqual([]);
  });

  it('pages to the first card the far edge cuts', () => {
    const { container } = render(() => <Rail><For each={cards(12)}>{() => <a href="#card">card</a>}</For></Rail>);
    const track = container.querySelector<HTMLElement>('[data-layout="rail"]')!;
    layout(track, { scrollLeft: 0, scrollWidth: 12 * 188 });
    track.getBoundingClientRect = () => ({ left: -8 }) as DOMRect;
    [...track.children].forEach((card, index) => {
      card.getBoundingClientRect = () => ({ left: index * 188, right: index * 188 + 172 }) as DOMRect;
    });
    const scrollTo = vi.fn();
    track.scrollTo = scrollTo;
    // The first card rests 8px inside the track, so 984px of it shows cards; card 5 is cut.
    fireEvent.click(container.querySelector('[data-rail-arrow="next"]')!);
    expect(scrollTo).toHaveBeenCalledWith({ left: 940, behavior: 'smooth' });
  });

  it('keeps its cards and drops the arrows when opened into the grid', () => {
    const [expanded, setExpanded] = createSignal(false);
    const { container } = render(() => <Rail expanded={expanded()}><a href="#a">A</a></Rail>);
    const card = container.querySelector('a');
    expect(container.querySelectorAll('[data-rail-arrow]')).toHaveLength(2);
    setExpanded(true);
    expect(container.querySelector('[data-layout="grid"] a')).toBe(card);
    expect(container.querySelectorAll('[data-rail-arrow]')).toHaveLength(0);
  });
});
