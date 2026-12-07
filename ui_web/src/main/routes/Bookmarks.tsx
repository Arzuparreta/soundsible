import { createEffect, createMemo, on, Show } from 'solid-js';
import { ViewHeader } from '../../shell/ViewHeader';
import { createCollectionSearch } from '../components/CollectionSearch';
import SavedEntities from '../components/SavedEntities';
import { MusicLink } from '../components/MusicLinks';
import { SkeletonToolbar } from '../../design/Skeleton';
import { matchesSavedEntity } from '../../lib/librarySearch';
import { entitiesLoading, savedEntities, type SavedEntity } from '../../lib/savedEntities';
import { reselectPrimaryTab } from '../../lib/tabNavigation';
import { t } from '../../lib/i18n';
import styles from './Bookmarks.module.css';
import { PageView, PrimaryScroll } from '../../shell/Page';

/** Dedicated route for bookmarked artists and albums, optionally filtered by kind. */
export default function Bookmarks(props: { kind?: SavedEntity['kind'] }) {
  const search = createCollectionSearch();
  createEffect(on(() => props.kind, search.reset, { defer: true }));
  const match = createMemo(() => {
    const query = search.query();
    return query ? (entry: SavedEntity) => matchesSavedEntity(entry, query) : undefined;
  });
  const canSearch = () => savedEntities().some(entry => !props.kind || entry.kind === props.kind);
  const title = () => props.kind === 'album'
    ? t('savedEntities.albums')
    : props.kind === 'artist' ? t('savedEntities.artists') : t('savedEntities.title');
  return (
    <PageView>
      <ViewHeader
        title={title()}
        search={canSearch() ? search.reveal : undefined}
        onTitleTap={() => reselectPrimaryTab('/bookmarks')}
      />
      <Show when={entitiesLoading() && !savedEntities().length}>
        <SkeletonToolbar />
      </Show>
      <PrimaryScroll class={styles.body}>
        <MusicLink class={styles.back} path="/">← {t('savedEntities.back')}</MusicLink>
        <SavedEntities kind={props.kind} expanded match={match()} />
      </PrimaryScroll>
    </PageView>
  );
}
