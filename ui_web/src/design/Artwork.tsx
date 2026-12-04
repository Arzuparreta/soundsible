import { onMount, splitProps, type JSX } from 'solid-js';
import { coverGradient } from '../lib/cover';
import { artworkCandidates } from '../lib/artworkVariants';
import { createArtworkImage } from './artworkImageState';
import styles from './Artwork.module.css';
export { ArtworkImage } from './ArtworkImage';

// The largest --cover-sm across interface sizes; avoids measuring each row.
const ROW_ARTWORK_SIZES = '60px';

/** Fixed-size row artwork renders through a persistent async-decoded `<img>`
 * inside a CSS-contained surface, falling back to its seeded gradient only
 * while missing or errored. */
export function ArtworkSurface(props: JSX.HTMLAttributes<HTMLSpanElement> & { seed: string; src?: string | null; thumbnail?: boolean }) {
  const [local, rest] = splitProps(props, ['seed', 'src', 'class', 'children', 'thumbnail']);
  const artwork = createArtworkImage(() => local.src, url => local.thumbnail ? artworkCandidates(url, true) : undefined);
  let image: HTMLImageElement | undefined;
  onMount(() => {
    if (image) artwork.loaded(image);
  });

  return (
    <span
      data-artwork-surface
      {...rest}
      class={local.class ? `${styles.surface} ${local.class}` : styles.surface}
      style={artwork.missing() ? { background: coverGradient(local.seed) } : undefined}
    >
      <img
        ref={image}
        fetchpriority={artwork.fetchPriority()}
        sizes={local.thumbnail ? ROW_ARTWORK_SIZES : undefined}
        srcset={artwork.srcset()}
        src={artwork.src()}
        alt=""
        decoding="async"
        draggable={false}
        class={styles.image}
        classList={{ [styles.imageVisible]: artwork.visible() }}
        onLoad={event => artwork.loaded(event.currentTarget)}
        onError={artwork.failed}
      />
      {local.children}
    </span>
  );
}
