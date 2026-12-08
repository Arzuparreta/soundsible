import { createMemo, For, Show } from 'solid-js';
import type { SavedEntity } from '../../lib/savedEntityIdentity';
import { t } from '../../lib/i18n';
import type { MenuEvent } from '../../lib/menuEvent';
import { MusicLink } from './MusicLinks';
import { CollectionGrid } from '../../shell/CollectionView';
import { IconButton } from '../../design/Control';
import { SkeletonCards, SkeletonRegion } from '../../design/Skeleton';
import { Rail, railLayout } from '../../design/Rail';
import { Section, sectionLayout, SkeletonSection } from '../../design/Section';
import { mediaCard, MediaCardContent } from '../../design/MediaCard';
import { MoreIcon, PinIcon } from '../../design/icons';
import Button from '../../design/Button';
import styles from './SavedEntities.module.css';

export interface SavedEntitiesProps {
  kind?: SavedEntity['kind'];
  expanded?: boolean;
  match?: (entry: SavedEntity) => boolean;
}

export function SavedEntityList(props: SavedEntitiesProps & {
  entries: readonly SavedEntity[];
  loading?: boolean;
  failed?: boolean;
  retry?: () => void;
  onOpen?: (path: string) => void;
  onMenu?: (entry: SavedEntity, event?: MenuEvent) => void;
}) {
  const source = (kind: SavedEntity['kind']) => props.entries.filter(entry => entry.kind === kind);
  const entries = createMemo(() => props.match ? props.entries.filter(props.match) : props.entries);
  const heading = (kind: SavedEntity['kind']) => t(kind === 'album' ? 'savedEntities.albums' : 'savedEntities.artists');
  const unifiedExpanded = () => Boolean(props.expanded && !props.kind);
  const renderCard = (entry: () => SavedEntity) => {
    const menu = (event?: MenuEvent) => props.onMenu?.(entry(), event);
    return <article class={styles.card} classList={{ [styles.withMenu]: Boolean(props.onMenu) }}>
      <MusicLink class={mediaCard.card} path={entry().destination} label={entry().name} onOpen={props.onOpen} onMenu={props.onMenu ? menu : undefined}>
        <MediaCardContent title={entry().name} cover={entry().cover} round={entry().kind === 'artist'}
          subtitle={entry().kind === 'album' && entry().artist ? entry().artist : undefined} />
      </MusicLink>
      <Show when={props.onMenu}><IconButton class={styles.menu} label={`${t('savedEntities.options')}: ${entry().name}`} aria-haspopup="dialog" onClick={menu}><MoreIcon size={18} /></IconButton></Show>
    </article>;
  };
  return <div class={sectionLayout.stack} aria-busy={props.loading}>
    {/* One line for the whole collection, whichever rows are shown: a failed
      * read is said once, with its retry, and never mistaken for "nothing bookmarked". */}
    <Show when={props.failed}>
      <p class={styles.status} role="status">
        <span><strong>{t('savedEntities.title')}</strong> · {t('common.loadFailed')}</span>
        <Button variant="secondary" size="sm" disabled={props.loading} onClick={() => props.retry?.()}>{t('common.retry')}</Button>
      </p>
    </Show>
    <Show when={unifiedExpanded() && props.loading && !props.entries.length}>
      <SkeletonRegion class={sectionLayout.stack}>
        <SkeletonSection>
          <SkeletonCards count={6} shape="round" lines={1} class={railLayout.grid} decorative />
        </SkeletonSection>
        <SkeletonSection>
          <SkeletonCards count={6} lines={2} class={railLayout.grid} decorative />
        </SkeletonSection>
      </SkeletonRegion>
    </Show>
    <Show when={unifiedExpanded() && !entries().length && !props.loading && !props.failed}>
      <p class={styles.empty}>{t(props.entries.length > 0 ? 'library.noCollectionMatches' : 'savedEntities.empty')}</p>
    </Show>
    <For each={props.kind ? [props.kind] : ['artist', 'album'] as const}>{kind => {
      const matches = createMemo(() => entries().filter(entry => entry.kind === kind));
      return <Show when={(props.expanded && Boolean(props.kind)) || matches().length}>
        <Section title={heading(kind)} icon={<PinIcon size={18} />} action={!props.expanded && !props.match && matches().length ? (
          <MusicLink class={sectionLayout.action} path={`/bookmarks/${kind === 'album' ? 'albums' : 'artists'}`} label={`${t('searchHome.seeAll')}: ${heading(kind)}`}>{t('searchHome.seeAll')}</MusicLink>
        ) : undefined}>
          <Show when={matches().length} fallback={<Show when={!props.loading && !props.failed} fallback={
            <Show when={props.expanded && props.loading && !props.entries.length}>
              <SkeletonCards count={12} shape={kind === 'artist' ? 'round' : 'square'} lines={kind === 'album' ? 2 : 1} class={railLayout.grid} />
            </Show>
          }>
            <p class={styles.empty}>{t(source(kind).length > 0 ? 'library.noCollectionMatches' : 'savedEntities.empty')}</p>
          </Show>}>
            <Show
              when={props.expanded || !!props.match}
              fallback={<Rail><For each={matches()}>{entry => renderCard(() => entry)}</For></Rail>}
            >
              <CollectionGrid items={matches()} class={railLayout.grid} threshold={24}>
                {entry => renderCard(entry)}
              </CollectionGrid>
            </Show>
          </Show>
        </Section>
      </Show>
    }}</For>
  </div>;
}
