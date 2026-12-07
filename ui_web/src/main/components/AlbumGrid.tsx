import { ArtistLinks, MusicLink } from './MusicLinks';
import { albumDestination, albumMusic } from '../../lib/musicNavigation';
import { Show } from 'solid-js';
import { CollectionGrid } from '../../shell/CollectionGrid';
import { coverUrl } from '../../lib/media';
import { trackCount } from '../../lib/format';
import { openAlbumMenu } from './albumActions';
import type { CatalogAlbum } from '../../types/music';
import metadata from '../../design/CollectionMetadata.module.css';
import styles from './AlbumGrid.module.css';
import { coverGradient } from '../../lib/cover';
import { CoverImage } from '../../shell/CoverImage';

/** Grid of album cards (square covers) linking to each record's detail view.
 *
 * The rows come from the engine's catalog, so a card is a record rather than a
 * title: two albums that happen to share a name are two cards, and a
 * compilation is credited to Various Artists. */
export default function AlbumGrid(props: { albums: CatalogAlbum[] }) {
  return (
    <CollectionGrid items={props.albums} class={styles.grid}>
        {(album) => {
          return (
            <div
              class={styles.card}
              data-pressable
            >
              {/* One link over the whole tile, the way the search cards do it:
                * the cover, the title, the credit line and the song count are
                * all the record, so all of them open it. The artist links keep
                * their own layer above it and stay separately reachable. */}
              <Show when={album().title.trim()}>
                <MusicLink class={styles.activate} path={albumDestination(albumMusic(album()))} label={album().title}
                  onMenu={(event) => openAlbumMenu(album(), {}, event)} />
              </Show>
              <div class={styles.sleeve}>
                <div class={styles.cover} style={{ position: 'relative', background: coverGradient(album().title) }}>
                  {/* Kept mounted per recycled card slot; ArtworkImage hides stale artwork until decoded. */}
                  <Show when={album().cover_track_id}>{(id) => <CoverImage src={coverUrl(id())} />}</Show>
                </div>
                <span class={styles.title}>{album().title}</span>
              </div>
              <ArtistLinks class={styles.artist} music={albumMusic(album())} />
              <span class={metadata.count}>{trackCount(album().track_count)}</span>
            </div>
          );
        }}
    </CollectionGrid>
  );
}
