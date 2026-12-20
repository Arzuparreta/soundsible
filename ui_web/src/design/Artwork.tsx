import { createEffect, createSignal, onCleanup, onMount, Show, splitProps, useContext, type JSX } from 'solid-js';
import { ArtworkWidthContext } from '../lib/artworkSlot';
import { artworkCandidates } from '../lib/artworkVariants';
import { coverGradient } from '../lib/cover';
import { createArtworkImage } from './artworkImageState';
import styles from './Artwork.module.css';

export const artworkScrim = styles.scrim;

function ArtworkBitmap(props: {
  artwork: ReturnType<typeof createArtworkImage>;
  sizes?: string;
  alt?: string;
  loading?: 'eager' | 'lazy';
  decoding?: 'sync' | 'async';
  imageRef?: (image: HTMLImageElement) => void;
}) {
  const { artwork } = props;
  let image!: HTMLImageElement;
  onMount(() => artwork.loaded(image));
  createEffect(() => {
    void artwork.src();
    void artwork.srcset();
    queueMicrotask(() => {
      if (image?.isConnected) artwork.loaded(image);
    });
  });
  return (
    <img
      ref={element => { image = element; props.imageRef?.(element); }}
      sizes={props.sizes}
      loading={props.loading}
      srcset={artwork.srcset()}
      src={artwork.src()}
      alt={props.alt ?? ''}
      decoding={props.decoding ?? 'async'}
      draggable={false}
      class={styles.image}
      classList={{ [styles.imageVisible]: artwork.visible() }}
      onLoad={event => artwork.loaded(event.currentTarget)}
      onError={artwork.failed}
    />
  );
}

// The largest --cover-sm across interface sizes; avoids measuring each row.
const ROW_ARTWORK_SIZES = '60px';

/** Fixed-size row artwork renders through a persistent async-decoded `<img>`
 * inside a CSS-contained surface, falling back to its seeded gradient only
 * while missing or errored. */
export function ArtworkSurface(props: JSX.HTMLAttributes<HTMLSpanElement> & { seed: string; src?: string | null; thumbnail?: boolean }) {
  const [local, rest] = splitProps(props, ['seed', 'src', 'class', 'children', 'thumbnail']);
  const artwork = createArtworkImage(() => local.src, url => local.thumbnail ? artworkCandidates(url, true) : undefined);
  return (
    <span
      data-artwork-surface
      {...rest}
      class={local.class ? `${styles.surface} ${local.class}` : styles.surface}
      style={artwork.missing() ? { background: coverGradient(local.seed) } : undefined}
    >
      <ArtworkBitmap artwork={artwork} sizes={local.thumbnail ? ROW_ARTWORK_SIZES : undefined} />
      {local.children}
    </span>
  );
}

/** Fills a responsive slot, reusing the grid's column width when available. */
export function ArtworkImage(props: {
  src?: string | null;
  eager?: boolean;
  alt?: string;
  variants?: { url: string; width: number }[];
}) {
  const artwork = createArtworkImage(() => props.src, url => props.variants?.length
    ? props.variants.map(variant => `${variant.url} ${variant.width}w`).join(', ')
    : artworkCandidates(url));
  const known = useContext(ArtworkWidthContext);
  const [image, setImage] = createSignal<HTMLImageElement>();
  const [measured, setWidth] = createSignal(320);
  const width = () => known ? Math.max(1, Math.ceil(known())) : measured();

  createEffect(() => {
    if (known || artwork.missing()) return;
    const target = image()?.parentElement;
    if (!target) return;
    const measure = () => setWidth(Math.max(1, Math.ceil(target.getBoundingClientRect().width)));
    measure();
    if (typeof ResizeObserver === 'undefined') return;
    const observer = new ResizeObserver(measure);
    observer.observe(target);
    onCleanup(() => observer.disconnect());
  });
  return (
    <Show when={!artwork.missing()}>
      <ArtworkBitmap artwork={artwork} sizes={`${width()}px`} alt={props.alt} imageRef={setImage}
        loading={props.eager || artwork.managed || artwork.warm() ? 'eager' : 'lazy'}
        decoding={props.eager || artwork.warm() ? 'sync' : 'async'} />
    </Show>
  );
}
