import { createComputed, createMemo, createSignal, on, type Accessor } from 'solid-js';
import { artworkFallback, isPaintedSource, rejectPreviewArtwork, rememberPaintedSource } from '../lib/artworkHints';
import { createArtworkLoad } from '../lib/artworkSlot';
import { artworkUrl } from '../lib/config';

/** Match the selected candidate, since a recycled img can still hold its
 * previous bitmap while its new src or srcset is being loaded. */
function hasCurrentImage(image: HTMLImageElement): boolean {
  if (!image.complete || !image.naturalWidth || !image.currentSrc) return false;
  if (image.currentSrc === image.src) return true;
  return image.srcset.split(', ').some(candidate => {
    const url = candidate.slice(0, candidate.lastIndexOf(' '));
    if (image.currentSrc === url) return true;
    try { return new URL(url, image.baseURI).href === image.currentSrc; }
    catch { return false; }
  });
}

export function createArtworkImage(
  input: Accessor<string | null | undefined>,
  candidates: (url: string) => string | undefined,
) {
  const direct = createMemo(() => artworkUrl(input()));
  const [fallback, setFallback] = createSignal<string>();
  const [loaded, setLoaded] = createSignal<string>();
  const [failed, setFailed] = createSignal(false);
  createComputed(on(direct, () => {
    setFallback(undefined);
    setLoaded(undefined);
    setFailed(false);
  }, { defer: true }));

  const resolved = createMemo(() => failed() ? undefined : fallback() ?? direct());
  const request = createArtworkLoad(resolved);
  const srcset = createMemo(() => {
    const url = request.source();
    return url ? candidates(url) : undefined;
  });
  // Keep the native fallback within the same bounded set, including in
  // WebKit when it starts fetching a dynamic src before applying srcset.
  const src = createMemo(() => srcset()?.split(', ', 1)[0].replace(/ \d+w$/, '') ?? request.source());

  return {
    src,
    srcset,
    managed: request.managed,
    fetchPriority: request.fetchPriority,
    missing: () => !direct() || failed(),
    warm: () => !request.managed && isPaintedSource(resolved()),
    visible: () => Boolean(request.source() && loaded() === request.source()),
    loaded(image: HTMLImageElement) {
      const url = request.source();
      if (!url || !hasCurrentImage(image)) return;
      request.finish();
      rememberPaintedSource(url);
      setLoaded(url);
    },
    failed() {
      if (!request.source()) return;
      request.finish();
      const old = artworkUrl(artworkFallback(input()));
      if (!fallback() && old && old !== direct()) {
        rejectPreviewArtwork(input());
        setFallback(old);
      } else {
        setFailed(true);
      }
    },
  };
}
