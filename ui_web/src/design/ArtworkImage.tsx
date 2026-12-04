import { createEffect, createSignal, onCleanup, onMount, Show, useContext } from 'solid-js';
import { ArtworkWidthContext } from '../lib/artworkSlot';
import { artworkCandidates } from '../lib/artworkVariants';
import { createArtworkImage } from './artworkImageState';
import styles from './Artwork.module.css';

/** Fills its positioned cover slot; observes the actual slot instead of
 * guessing a grid width. The browser chooses the appropriate density. */
export function ArtworkImage(props: {
  src?: string | null;
  eager?: boolean;
  alt?: string;
  variants?: { url: string; width: number }[];
}) {
  const artwork = createArtworkImage(() => props.src, url => props.variants?.length
    ? props.variants.map(variant => `${variant.url} ${variant.width}w`).join(', ')
    : artworkCandidates(url));
  let image: HTMLImageElement | undefined;
  const known = useContext(ArtworkWidthContext);
  const [measured, setWidth] = createSignal(320);
  const width = () => (known ? Math.max(1, Math.ceil(known())) : measured());
  onMount(() => {
    if (image) artwork.loaded(image);
  });

  createEffect(() => {
    if (known || !props.src || !image) return;
    const target = image.parentElement;
    if (!target) return;
    const measure = () => setWidth(Math.max(1, Math.ceil(target.getBoundingClientRect().width)));
    measure();
    if (typeof ResizeObserver === 'undefined') return;
    const observer = new ResizeObserver(measure);
    observer.observe(target);
    onCleanup(() => observer.disconnect());
  });
  return <Show when={!artwork.missing()}>
    <img ref={image} sizes={`${width()}px`} fetchpriority={artwork.fetchPriority()}
      loading={props.eager || artwork.managed || artwork.warm() ? 'eager' : 'lazy'}
      srcset={artwork.srcset()} src={artwork.src()} alt={props.alt ?? ''}
      decoding={artwork.warm() ? 'sync' : 'async'} draggable={false}
      class={styles.image} classList={{ [styles.imageVisible]: artwork.visible() }}
      onLoad={event => artwork.loaded(event.currentTarget)} onError={artwork.failed} />
  </Show>;
}
