import { NoCollectionMatches, type CollectionSearchState } from './CollectionSearch';
import { trackSearchFields } from '../../lib/librarySearch';
import { createMemo, createSignal, createUniqueId, For, Show, type JSX } from 'solid-js';
import type { AlbumSummary, ArtistSummary, CatalogItem } from '../../types/music';
import type { SavedEntity } from '../../lib/savedEntityIdentity';
import { albumPath, artistPath } from '../../lib/artistRoute';
import { formatRecordType, formatReleaseDate } from '../lib/releaseFormat';
import { t } from '../../lib/i18n';
import { EmptyState } from '../../shell/EmptyState';
import { CoverImage } from '../../shell/CoverImage';
import { coverGradient } from '../../lib/cover';
import { Rail } from '../../design/Rail';
import { ExpandAction, Section, sectionLayout } from '../../design/Section';
import { mediaCard, MediaCardContent } from '../../design/MediaCard';
import styles from './ArtistDiscoveryView.module.css';

export function formatFans(n: number): string {
  if (n >= 1_000_000) return `${(n / 1_000_000).toFixed(1).replace(/\.0$/, '')}M`;
  if (n >= 1_000) return `${(n / 1_000).toFixed(1).replace(/\.0$/, '')}K`;
  return String(n);
}

/** "125.7K fans", from the same sentence the profile header uses. */
export function fansLabel(n: number): string {
  return t('artist.fans', { n: formatFans(n) });
}

export interface ArtistDiscoveryLink { entity: SavedEntity; class: string; children: JSX.Element }

/** Shelves longer than this offer "See all", which lays every card out in a grid. */
const SHELF_PEEK = 4;
/** Top tracks shown before "See all" opens the rest. */
const TOP_TRACKS_PEEK = 5;

/** One discography shelf: a rail that "See all" opens into the browse grid. */
function Shelf(props: { title: string; count: number; children: JSX.Element }) {
  const [open, setOpen] = createSignal(false);
  const id = createUniqueId();
  return <Section title={props.title}
    action={props.count > SHELF_PEEK ? <ExpandAction open={open()} controls={id} section={props.title} onToggle={() => setOpen(value => !value)} /> : undefined}>
    <Rail id={id} expanded={open()}>{props.children}</Rail>
  </Section>;
}

const releaseEntity = (release: AlbumSummary, artistName: string): SavedEntity => ({
  kind: 'album', name: release.title, artist: artistName, cover: release.cover,
  destination: albumPath(release.title, artistName, { view: 'discover', deezerId: release.deezer_id }),
});

/** Reusable release shelf (Albums, Singles & EPs, More by artist) shared across web and Android. */
export function ReleaseShelf(props: {
  title: string;
  artistName: string;
  releases: AlbumSummary[];
  renderLink: (link: ArtistDiscoveryLink) => JSX.Element;
}) {
  return <Shelf title={props.title} count={props.releases.length}>
    <For each={props.releases}>{album => props.renderLink({
      class: mediaCard.card,
      entity: releaseEntity(album, props.artistName),
      children: <MediaCardContent title={album.title} cover={album.cover} subtitle={album.year ? String(album.year) : undefined} />,
    })}</For>
  </Shelf>;
}

/** Discography layout shared by the web player and native Android transport. */
export function ArtistDiscoveryView(props: {
  topTracks: CatalogItem[]; albums: AlbumSummary[]; singlesEps: AlbumSummary[]; related: ArtistSummary[];
  latestRelease?: AlbumSummary | null;
  loading: boolean; artistName: string; search: CollectionSearchState;
  /** `index` is the row's 1-based place in `queue`, the rows on screen; `rank`
   * is its place among the top tracks, which filtering does not change. */
  renderSong: (item: CatalogItem, index: () => number, queue: () => CatalogItem[], rank: number) => JSX.Element;
  renderLink: (link: ArtistDiscoveryLink) => JSX.Element;
}) {
  const search = props.search;
  const topTracks = createMemo(() => props.topTracks.slice(0, 10));
  const matches = search.filter(topTracks, trackSearchFields);
  const rank = search.positions(topTracks);
  const [allTracks, setAllTracks] = createSignal(false);
  const tracksId = createUniqueId();
  // A filter looks through all ten; otherwise the first five, until asked.
  const shown = createMemo(() => allTracks() || search.query() ? matches() : matches().slice(0, TOP_TRACKS_PEEK));
  // One honest empty state for the whole profile rather than a "nothing here"
  // line under every heading.
  const nothing = () => !props.loading && !props.latestRelease && !props.topTracks.length && !props.albums.length
    && !props.singlesEps.length && !props.related.length;
  const latestMeta = (release: AlbumSummary) =>
    [formatRecordType(release.record_type || 'album'), formatReleaseDate(release.release_date, release.year)].filter(Boolean).join(' · ');
  return <div class={sectionLayout.stack}>
    <Show when={nothing()}><EmptyState compact>{t('artist.noCatalogData')}</EmptyState></Show>
    <Show when={topTracks().length || props.latestRelease}>
      <div class={styles.lead}><div class={styles.leadGrid}>
        <Show when={topTracks().length > 0}>
          <Section title={t('artist.topTracks')} class={styles.popular}
            action={topTracks().length > TOP_TRACKS_PEEK && !search.query()
              ? <ExpandAction open={allTracks()} controls={tracksId} section={t('artist.topTracks')} onToggle={() => setAllTracks(value => !value)} />
              : undefined}>
            <Show when={shown().length} fallback={<NoCollectionMatches />}>
              <div id={tracksId} class={sectionLayout.rows}>
                <For each={shown()}>{(item, index) => props.renderSong(item, () => index() + 1, shown, rank(item))}</For>
              </div>
            </Show>
          </Section>
        </Show>
        <Show when={props.latestRelease}>
          {(latest) => (
            <Section title={t('artist.latestRelease')} class={styles.latest} data-testid="artist-latest-release">
              {props.renderLink({
                class: styles.latestCard,
                entity: releaseEntity(latest(), props.artistName),
                children: <>
                  <span class={styles.latestCover} style={{ background: coverGradient(latest().title) }}><CoverImage src={latest().cover} /></span>
                  <span class={styles.latestBody}>
                    <span class={styles.latestTitle}>{latest().title}</span>
                    <Show when={latestMeta(latest())}>{(meta) => <span class={styles.latestMeta}>{meta()}</span>}</Show>
                  </span>
                </>,
              })}
            </Section>
          )}
        </Show>
      </div></div>
    </Show>
    <Show when={props.albums.length > 0}>
      <ReleaseShelf title={t('artist.albums')} artistName={props.artistName} releases={props.albums} renderLink={props.renderLink} />
    </Show>
    <Show when={props.singlesEps.length > 0}>
      <ReleaseShelf title={t('artist.singlesEps')} artistName={props.artistName} releases={props.singlesEps} renderLink={props.renderLink} />
    </Show>
    <Show when={props.related.length > 0}>
      <Shelf title={t('artist.related')} count={props.related.length}>
        <For each={props.related}>{artist => props.renderLink({ class: mediaCard.card,
          entity: { kind: 'artist', name: artist.name, cover: artist.picture, destination: artistPath(artist.name, { view: 'discover', deezerId: artist.deezer_id }) },
          children: <MediaCardContent title={artist.name} cover={artist.picture} round subtitle={fansLabel(artist.nb_fans)} /> })}</For>
      </Shelf>
    </Show>
  </div>;
}
