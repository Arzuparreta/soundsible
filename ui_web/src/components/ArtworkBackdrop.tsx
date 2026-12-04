import { createEffect, createSignal, onCleanup, onMount, untrack } from 'solid-js';
import { getCachedStageImage, loadStageImage, rasterizeStageBackdrop, type StageArtwork } from '../lib/stageBackdrop';

/**
 * Renders one crossfade backdrop layer from the shared 240px blurred bitmap
 * cache without re-blurring on resize or duplicate mounts.
 */
export function ArtworkBackdrop(props: {
  artwork?: StageArtwork;
  active: boolean;
  visible: boolean;
  class: string;
  activeClass: string;
  driftClass?: string;
  hiddenClass?: string;
  hidden?: boolean;
  playerMark?: boolean;
}) {
  let element!: HTMLDivElement;
  let canvas!: HTMLCanvasElement;
  const [cssFallback, setCssFallback] = createSignal(false);
  const [ready, setReady] = createSignal(false);
  let image: HTMLImageElement | undefined;
  let frame = 0;
  let context: CanvasRenderingContext2D | null = null;
  let lastKey = '';

  const paint = () => {
    const artwork = props.artwork;
    if (!artwork || !props.visible || !context || !image?.naturalWidth || !element.clientWidth || !element.clientHeight) return;
    // Read the theme recipe with its original filter enabled. Keep it on the
    // wrapper until the bitmap is complete, so loading/failure has a fallback.
    delete element.dataset.rasterized;
    const filter = getComputedStyle(element).filter;
    if (!filter || filter === 'none') {
      lastKey = '';
      setReady(false);
      return;
    }
    const key = `${artwork.key}|${filter}`;
    if (key === lastKey) {
      element.dataset.rasterized = '';
      setReady(true);
      return;
    }
    const cached = rasterizeStageBackdrop(artwork, image, filter);
    if (!cached) {
      setReady(false);
      return;
    }
    canvas.width = cached.canvas.width;
    canvas.height = cached.canvas.height;
    canvas.dataset.sourceFilter = filter;
    if (cached.filterApplied) context.filter = 'none';
    context.drawImage(cached.canvas, 0, 0);
    // Keep the scaled blur radius on the context without re-applying blur.
    if (cached.filterApplied) context.filter = cached.scaledFilter;
    // WebKit can paint a 2D canvas even when it lacks Canvas2D.filter.
    // Keep the CSS blur on that canvas and still reuse the shared image.
    element.toggleAttribute('data-css-filter', !cached.filterApplied);
    lastKey = key;
    element.dataset.rasterized = '';
    setReady(true);
  };

  const schedule = () => {
    cancelAnimationFrame(frame);
    frame = requestAnimationFrame(paint);
  };

  createEffect(() => { if (props.visible) schedule(); });

  onMount(() => {
    context = typeof CanvasRenderingContext2D !== 'undefined' ? canvas.getContext('2d') : null;
    if (!context) {
      context = null;
      setCssFallback(true);
      return;
    }
    const resize = typeof ResizeObserver === 'function'
      ? new ResizeObserver(() => { if (props.visible && !untrack(ready)) schedule(); })
      : null;
    resize?.observe(element);
    const theme = typeof MutationObserver === 'function'
      ? new MutationObserver(() => { if (props.visible) schedule(); })
      : null;
    theme?.observe(document.documentElement, { attributes: true, attributeFilter: ['data-theme', 'data-custom-colors'] });
    schedule();
    onCleanup(() => {
      resize?.disconnect();
      theme?.disconnect();
      cancelAnimationFrame(frame);
    });
  });

  createEffect(() => {
    const source = props.artwork;
    setReady(false);
    lastKey = '';
    if (element) delete element.dataset.rasterized;
    image = undefined;
    if (!source) return;
    const cached = getCachedStageImage(source);
    if (cached) {
      image = cached;
      schedule();
      return;
    }
    let cancelled = false;
    void loadStageImage(source).then((loaded) => {
      if (cancelled || !loaded) return;
      image = loaded;
      schedule();
    });
    onCleanup(() => { cancelled = true; });
  });

  return (
    <div
      ref={element}
      class={props.class}
      classList={{
        [props.activeClass]: props.active,
        ...(props.driftClass ? { [props.driftClass]: props.active } : {}),
        ...(props.hiddenClass ? { [props.hiddenClass]: Boolean(props.hidden) } : {}),
      }}
      style={{ 'background-image': cssFallback() && props.artwork ? `url("${props.artwork.src}")` : undefined }}
      data-player-backdrop={props.playerMark ? (props.active ? 'active' : 'inactive') : undefined}
      aria-hidden="true"
    >
      <canvas ref={canvas} width={0} height={0} hidden={!ready()} />
    </div>
  );
}
