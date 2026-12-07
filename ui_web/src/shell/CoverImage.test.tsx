import { fireEvent, render } from '@solidjs/testing-library';
import { describe, expect, it, vi } from 'vitest';
import { createSignal } from 'solid-js';
import { CoverImage } from './CoverImage';
import { ArtworkLoadContext } from '../lib/artworkSlot';
import { artworkCandidates } from '../lib/artworkVariants';
import { coverUrl, registerArtworkMetadata, trackCoverUrl } from '../lib/media';
vi.mock('../lib/config', () => ({ apiOrigin: () => '', mediaOrigin: () => '', artworkUrl: (url?: string | null) => url || undefined }));

describe('responsive artwork', () => {
  it('offers density variants and caps at real cropped resolution', () => {
    registerArtworkMetadata([{ id: 'song', artwork_revision: 'original-1', artwork_width: 1280, artwork_height: 720 }]);
    const candidates = artworkCandidates(coverUrl('song'))!;
    expect(candidates).toContain('160w');
    expect(candidates).toContain('320w');
    expect(candidates).toContain('640w');
    expect(candidates).toContain('720w');
    expect(candidates).not.toContain('960w');
    expect(candidates).toContain('rev=original-1');
    expect(candidates).toContain('fit=square');
  });
  it('uses the library master even if playback carries an obsolete thumbnail', () => {
    expect(trackCoverUrl({ id: 'owned', cover: 'https://example.com/low.jpg' })).toContain('/api/static/cover/owned');
    expect(trackCoverUrl({ id: 'preview', source: 'preview', cover: 'https://example.com/low.jpg' })).toBe('https://example.com/low.jpg');
  });
  it('loads active artwork immediately and retries a failed image after change', () => {
    const [src, setSrc] = createSignal('/api/static/cover/one');
    const { container } = render(() => <div><CoverImage src={src()} eager /></div>);
    expect(container.querySelector('img')!.getAttribute('loading')).toBe('eager');
    fireEvent.error(container.querySelector('img')!);
    expect(container.querySelector('img')).toBeNull();
    setSrc('/api/static/cover/two');
    expect(container.querySelector('img')!.src).toContain('/cover/two');
  });
  it('never exposes the unbounded original as the native image fallback', () => {
    const { container } = render(() => <div><CoverImage src="/api/static/cover/owned" eager /></div>);
    const image = container.querySelector('img')!;
    const fallback = new URL(image.src);
    expect(fallback.searchParams.get('size')).toBe('160');
    expect(fallback.searchParams.get('fit')).toBe('square');
    expect(image.getAttribute('srcset')).toContain(`${image.getAttribute('src')} 160w`);
  });
  it('does not invent variants for external images', () => {
    expect(artworkCandidates('https://example.com/image.jpg')).toBeUndefined();
    const { container } = render(() => <div><CoverImage src="https://example.com/image.jpg" /></div>);
    expect(container.querySelector('img')!.getAttribute('srcset')).toBeNull();
    expect(container.querySelector('img')!.getAttribute('loading')).toBe('lazy');
  });
});

it('reuses the immediate decoding path only for previously painted artwork', () => {
  const first = render(() => <div><CoverImage src="/warm-session-artwork.jpg" /></div>);
  const image = first.container.querySelector('img')!;
  expect(image).toHaveAttribute('loading', 'lazy');
  Object.defineProperties(image, {
    complete: { value: true },
    currentSrc: { value: image.src },
    naturalWidth: { value: 160 },
  });
  fireEvent.load(image);
  first.unmount();
  const [src, setSrc] = createSignal('/warm-session-artwork.jpg');
  const second = render(() => <div><CoverImage src={src()} /></div>);
  expect(second.container.querySelector('img')).toHaveAttribute('loading', 'eager');
  expect(second.container.querySelector('img')).toHaveAttribute('decoding', 'sync');
  setSrc('/unseen-session-artwork.jpg');
  expect(second.container.querySelector('img')).toHaveAttribute('loading', 'lazy');
  expect(second.container.querySelector('img')).toHaveAttribute('decoding', 'async');
});

it('keeps a recycled slot hidden until its current image is ready', () => {
  const [src, setSrc] = createSignal('/first.jpg');
  const { container } = render(() => <div><CoverImage src={src()} /></div>);
  const img = container.querySelector('img')!;
  let actual = img.src;
  Object.defineProperties(img, {
    complete: { value: true },
    currentSrc: { get: () => actual },
    naturalWidth: { value: 160 },
  });
  fireEvent.load(img);
  expect(img.className).toContain('imageVisible');
  setSrc('/second.jpg');
  fireEvent.load(img);
  expect(img.className).not.toContain('imageVisible');
  actual = img.src;
  fireEvent.load(img);
  expect(img.className).toContain('imageVisible');
});

it('cancels a queued source when the slot leaves view and keeps an attached source until reuse', () => {
  const [src, setSrc] = createSignal('/queued.jpg');
  const [visible, setVisible] = createSignal(true);
  const pending = new Set<() => void>();
  const { container } = render(() => (
    <ArtworkLoadContext.Provider value={{
      visible,
      enqueue(start) {
        pending.add(start);
        return () => { pending.delete(start); };
      },
    }}>
      <CoverImage src={src()} />
    </ArtworkLoadContext.Provider>
  ));
  const img = container.querySelector('img')!;
  expect(pending.size).toBe(1);
  setVisible(false);
  expect(pending.size).toBe(0);
  setSrc('/admitted.jpg');
  expect(img).not.toHaveAttribute('src');

  setVisible(true);
  const start = pending.values().next().value!;
  pending.delete(start);
  start();
  setVisible(false);
  expect(img).toHaveAttribute('src', '/admitted.jpg');
  setSrc('/recycled.jpg');
  expect(img).not.toHaveAttribute('src');
  expect(pending.size).toBe(0);
});

it('keeps the previous preview image when an optional upgrade fails', async () => {
  const { registerPreviewArtwork } = await import('../lib/media');
  const track = { id: 'abcdefghijk', source: 'preview' as const, cover: 'https://i.ytimg.com/vi/abcdefghijk/mqdefault.jpg' };
  registerPreviewArtwork(track.id, { url: 'https://i.ytimg.com/vi/abcdefghijk/maxresdefault.jpg', width: 1280, height: 720 });
  const view = render(() => <div><CoverImage src={trackCoverUrl(track)} /></div>);
  const img = view.container.querySelector('img')!;
  expect(img.src).toContain('maxresdefault');
  img.dispatchEvent(new Event('error'));
  expect(view.container.querySelector('img')?.src).toBe(track.cover);
});
