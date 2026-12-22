import type { AppBarAction } from '../../lib/appBar';
import { CatalogCollectionStatus } from '../components/CatalogCollectionStatus';
import { openCatalogEntityMenu } from '../components/savedEntityActions';
import { ArtistLinks, MusicLink } from '../components/MusicLinks';
import { catalogMusic, catalogDestination } from '../../lib/musicNavigation';
import { reselectPrimaryTab } from '../../lib/tabNavigation';
import { ViewHeader } from '../../shell/ViewHeader';
import { createMemo, For, Match, Show, Switch, type Accessor, type JSX } from 'solid-js';
import { isPlayingItem, isPlayingResult } from '../../stores';
import { coverUrl } from '../../lib/media';
import { SearchDiscovery } from '../components/SearchDiscovery';
import { t as tr } from '../../lib/i18n';
import { searchHistoryEnabled } from '../../lib/searchHistory';
import { CloseIcon, RefreshIcon } from '../../design/icons';
import { itemArtist } from '../../lib/catalogItem';
import SearchResultRow from '../components/SearchResultRow';
import type { CatalogItem } from '../../types/music';
import styles from './Search.module.css';
import { SkeletonRegion } from '../../design/Skeleton';
import { SearchLoading, SongsSkeleton } from './SearchLoading';
import { Section, sectionLayout } from '../../design/Section';
import { ChipGroup } from '../../design/ChipGroup';
import { Rail } from '../../design/Rail';
import { mediaCard, MediaCardContent } from '../../design/MediaCard';
import { Control } from '../../design/Control';
import { EmptyState } from '../../shell/EmptyState';
import { createResponsiveTap } from '../../lib/responsiveTap';
import { SearchField } from '../../shell/SearchField';
import { CatalogResultRow } from '../components/CatalogResultRow';
import { TopResultCard } from '../components/TopResultCard';
import { PageView, PrimaryScroll } from '../../shell/Page';
import { createSearchScreen, type SearchTab, tabs, TAB_SECTION_ID } from './SearchScreen';

export type { SearchTab } from './SearchScreen';

/** What a filter says when the response holds nothing of its kind. */
const TAB_EMPTY: Record<Exclude<SearchTab, 'all'>, () => string> = {
  'track,library_track': () => tr('search.noSongs'),
  artist: () => tr('search.noArtists'),
  album: () => tr('search.noAlbums'),
};

/** The filter a section's "See all" opens: the reverse of TAB_SECTION_ID. */
const SECTION_TAB: Partial<Record<string, SearchTab>> = Object.fromEntries(
  (Object.entries(TAB_SECTION_ID) as Array<[SearchTab, string]>).filter(([tab]) => tab !== 'all').map(([tab, section]) => [section, tab]),
);

export default function Search() {
  const model = createSearchScreen();
  return <SearchView model={model} />;
}

function SearchView(props: { model: ReturnType<typeof createSearchScreen> }) {
  const {
    searchParams,
    domain,
    q,
    tab,
    items,
    interpretedAs,
    loading,
    searchError,
    youtubeResults,
    youtubeDirect,
    youtubeLoading,
    youtubeError,
    suggestions,
    showSuggest,
    setShowSuggest,
    searchFocused,
    setSearchFocused,
    discoveryReady,
    setDiscoveryReady,
    recents,
    discoverControl,
    setDiscoverControl,
    showDiscoverRefresh,
    sharedCapsule,
    sharedItem,
    sharedLoading,
    sharedError,
    sharedInvalid,
    explicitDomain,
    searchInput,
    attachSearchInput,
    topResult,
    songsPreview,
    songsTotal,
    visibleSections,
    hasVisibleResults,
    queryTooShort,
    sectionTitle,
    openSharedTrack,
    retryCatalog,
    stale,
    attachResults,
    runYouTube,
    ytPending,
    commit,
    forgetRecent,
    onInput,
    setActiveTab,
    setActiveDomain,
    itemCoverStyle,
    playItem,
    saveItem,
    previewYouTube,
    showFilters,
  } = props.model;

  const refreshCommands = (): AppBarAction[] => showDiscoverRefresh() ? [{
    label: tr('searchHome.refresh'),
    icon: () => <RefreshIcon class={discoverControl()?.refreshing ? styles.spinning : undefined} />,
    disabled: Boolean(discoverControl()?.refreshing),
    busy: Boolean(discoverControl()?.refreshing),
    onSelect: () => discoverControl()?.refresh(),
  }] : [];
  // The row plays what it shows, whichever query that came from.
  const songRow = (item: Accessor<CatalogItem>) => <CatalogResultRow showLibraryStatus item={item()} active={isPlayingItem(item())}
    onPlay={() => playItem(item())} onDownload={() => void saveItem(item())} />;

  return (
    <PageView>
      {/* Suggestions and recent searches live as long as focus stays anywhere
          in this box, so Tab can reach them from the field. */}
      <div
        class={styles.searchBox}
        onFocusOut={(event) => {
          if (event.currentTarget.contains(event.relatedTarget as Node | null)) return;
          setSearchFocused(false);
          setShowSuggest(false);
        }}
        onKeyDown={(event) => {
          if (event.key !== 'Escape' || event.target === searchInput()) return;
          setSearchFocused(false);
          setShowSuggest(false);
          searchInput()?.focus();
        }}
      >
        <ViewHeader
          title={tr('nav.search')}
          onTitleTap={() => reselectPrimaryTab('/search')}
          barActions={refreshCommands()}
          fieldWidth="measure"
          field={
            <SearchField
              placeholder={tr('search.placeholder')}
              value={q()}
              global
              inputRef={(element) => {
                attachSearchInput(element);
              }}
              onInput={onInput}
              onFocus={() => { setSearchFocused(true); setShowSuggest(domain() === 'youtube'); }}
              onKeyDown={(e) => {
                if (e.key === 'Enter') commit(e.currentTarget.value);
                if (e.key === 'Escape') { setShowSuggest(false); setSearchFocused(false); }
              }}
            />
          }
          filters={showFilters() ? (
            <ChipGroup label={tr('search.filterResults')} value={tab()} onChange={setActiveTab}
              options={tabs.map((option) => ({ value: option.id, label: option.label() }))} />
          ) : undefined}
        />
        <Show when={searchHistoryEnabled() && searchFocused() && !q().trim() && recents().length > 0}>
          <div class={styles.suggest} role="group" aria-labelledby="search-recents-heading">
            <h2 class={styles.recentHeading} id="search-recents-heading">{tr('search.recentsSection')}</h2>
            <For each={recents()}>{(value) => <div class={styles.recentRow}>
              <button class={styles.suggestItem} type="button"
                onMouseDown={(event) => event.preventDefault()} onClick={() => commit(value)}>
                <SearchIcon /><span>{value}</span>
              </button>
              <button class={styles.recentRemove} type="button"
                aria-label={tr('search.removeRecent', { query: value })}
                title={tr('search.removeRecent', { query: value })}
                onMouseDown={(event) => event.preventDefault()} onClick={() => forgetRecent(value)}>
                <CloseIcon size={16} />
              </button>
            </div>}</For>
          </div>
        </Show>
        <Show when={domain() === 'youtube' && showSuggest() && q().trim().length >= 2 && suggestions().length > 0}>
          <div class={styles.suggest}>
            <For each={suggestions()}>
              {(value) => (
                <button class={styles.suggestItem} type="button" onMouseDown={(e) => e.preventDefault()} onClick={() => commit(value)}>
                  <SearchIcon />
                  <span>{value}</span>
                </button>
              )}
            </For>
          </div>
        </Show>
      </div>

      <Show when={!sharedCapsule() && !sharedInvalid() && domain() === 'youtube' && explicitDomain() === 'youtube'}>
        <div class={styles.mode}>
          <span class={styles.modeLabel}>{tr('search.ytMode')}</span>
          <button class={styles.modeExit} type="button" onClick={() => setActiveDomain('music')}>
            {tr('search.backToMusic')}
          </button>
        </div>
      </Show>

      <PrimaryScroll
        class={styles.scroll}
        ready={() => !loading() && !youtubeLoading() && !sharedLoading() && (!!q().trim() || discoveryReady())}
      >
        {/* Mounted once for a whole word, so a screen reader hears "Loading" when
            the results stop being the answer, not once per letter. */}
        <Show when={loading() && hasVisibleResults() && domain() === 'music'}>
          <div class={styles.loadingBar} role="status" aria-live="polite" aria-label={tr('common.loading')}>
            <span>{tr('common.loading')}</span>
          </div>
        </Show>
        <Switch>
          <Match when={sharedInvalid()}>
            <EmptyState compact tone="danger">{tr('search.sharedInvalid')}</EmptyState>
          </Match>
          <Match when={sharedCapsule()}>
            <div class={styles.results}>
              <Show when={sharedLoading()}>
                <SkeletonRegion>
                  <SongsSkeleton count={1} />
                </SkeletonRegion>
              </Show>
              <Show when={!sharedLoading() && sharedError()}>
                <EmptyState compact tone="danger">
                  {tr('search.sharedUnavailable')}{' '}
                  <button
                    class={styles.retry}
                    type="button"
                    onClick={() => {
                      const capsule = sharedCapsule();
                      if (capsule) openSharedTrack(capsule);
                    }}
                  >
                    {tr('common.retry')}
                  </button>
                </EmptyState>
              </Show>
              <Show when={sharedItem()}>
                {(item) => (
                  <Section title={tr('search.sharedSection')}>
                    <div class={sectionLayout.rows}>{songRow(item)}</div>
                  </Section>
                )}
              </Show>
            </div>
          </Match>
          <Match when={!q().trim()}>
            <SearchDiscovery section={typeof searchParams.browse === 'string' ? searchParams.browse : undefined}
              onReady={setDiscoveryReady} onRefreshControl={setDiscoverControl}
              onPlay={playItem} onSave={(item) => void saveItem(item)} />
          </Match>
          <Match when={queryTooShort()}>
            <p class={styles.hint} role="status">{tr('search.typeMore')}</p>
          </Match>
          <Match when={domain() === 'youtube'}>
            <div class={styles.results}>
              <Show when={youtubeLoading() && youtubeResults().length === 0 && !youtubeDirect()}>
                <SkeletonRegion>
                  <SongsSkeleton count={8} />
                </SkeletonRegion>
              </Show>

              <Show when={ytPending() && !youtubeLoading() && !youtubeDirect() && youtubeResults().length === 0 && q().trim().length >= 2}>
                <EmptyState compact>{tr('search.ytPressEnter')}</EmptyState>
              </Show>

              <Show when={!ytPending() && !youtubeLoading() && !youtubeDirect() && youtubeResults().length === 0 && q().trim().length >= 2}>
                <EmptyState compact tone={youtubeError() ? 'danger' : 'neutral'}>
                  {youtubeError() ? (
                    <>
                      {tr('search.ytErrorHint')}{' '}
                      <button class={styles.retry} type="button" onClick={() => runYouTube(q())}>
                        {tr('common.retry')}
                      </button>
                    </>
                  ) : (
                    tr('search.ytNoResults')
                  )}
                </EmptyState>
              </Show>

              <Show when={youtubeDirect()}>
                {(result) => (
                  <Section title={tr('search.ytDirectSection')}>
                    <div class={sectionLayout.rows}>
                      <SearchResultRow r={result()} active={isPlayingResult(result())} onPreview={() => previewYouTube(result())} />
                    </div>
                  </Section>
                )}
              </Show>

              <Show when={youtubeResults().length > 0}>
                <Section title={tr('search.ytResultsSection')}>
                  <div class={sectionLayout.rows}>
                    <For each={youtubeResults()}>
                      {(result) => <SearchResultRow r={result} active={isPlayingResult(result)} onPreview={() => previewYouTube(result)} />}
                    </For>
                  </div>
                </Section>
              </Show>
            </div>
          </Match>
          <Match when={loading() && !hasVisibleResults()}>
            <SearchLoading tab={tab()} />
          </Match>
          <Match when={!hasVisibleResults() && searchError()}>
            <CatalogFailed onRetry={retryCatalog} />
          </Match>
          <Match when={!hasVisibleResults()}>
            <EmptyState compact>
              <Switch>
                {/* The response has results, just none of this kind. */}
                <Match when={tab() !== 'all' && items().length > 0}>
                  {TAB_EMPTY[tab() as Exclude<SearchTab, 'all'>]()}{' '}
                  <button class={styles.retry} type="button" onClick={() => setActiveTab('all')}>
                    {tr('search.showAllResults')}
                  </button>
                </Match>
                <Match when={true}>
                  {tr('search.catalogNoResults')}{' '}
                  <button class={styles.retry} type="button" onClick={() => setActiveDomain('youtube')}>
                    {tr('search.searchInYt')}
                  </button>
                </Match>
              </Switch>
            </EmptyState>
          </Match>
          <Match when={true}>
            <div
              ref={attachResults}
              class={styles.results}
              data-search-results
              // Busy only while these are an earlier query's results. A quick
              // answer still missing the providers is already this query's.
              aria-busy={stale()}
            >
              <Show when={interpretedAs()}>
                {(name) => (
                  <p class={styles.interpretation}>
                    {tr('search.interpretedAs', { name: name() })}
                  </p>
                )}
              </Show>
              {/* The answer and the songs it leads to share the row when the
                  results column has room, including when the player is docked. */}
              <Show when={tab() === 'all' && (topResult() || songsPreview().length > 0)}>
                <div
                  class={styles.topBlock}
                  classList={{ [styles.shared]: !!topResult() && songsPreview().length > 0 }}
                  data-search-top-block
                >
                  <Show when={topResult()}>
                    {(item) => (
                      <Section title={tr('search.topResultSection')}>
                        <TopResultCard
                          item={item()}
                          active={isPlayingItem(item())}
                          coverStyle={itemCoverStyle}
                          onPick={() => playItem(item())}
                        />
                      </Section>
                    )}
                  </Show>
                  <Show when={songsPreview().length > 0}>
                    <Section title={tr('search.tabSongs')} action={songsTotal() > songsPreview().length ? (
                      <Control class={sectionLayout.action} onClick={() => setActiveTab('track,library_track')}>
                        {tr('search.seeAllSongs', { count: String(songsTotal()) })}
                      </Control>
                    ) : undefined}>
                      <div class={sectionLayout.rows}><ForEachId each={songsPreview()}>{songRow}</ForEachId></div>
                    </Section>
                  </Show>
                </div>
              </Show>
              {/* Everything else in the order the server decided. An album
                  search leads with albums; an artist search leads with the
                  artist. It used to be songs, then artists, then albums, every
                  single time. */}
              <ForEachId each={visibleSections()}>
                {(section) => (
                  <Switch>
                    <Match when={section().layout === 'rows'}>
                      <Section title={sectionTitle(section().id)}>
                        <div class={sectionLayout.rows}><ForEachId each={section().items}>{songRow}</ForEachId></div>
                      </Section>
                    </Match>
                    <Match when={true}>
                      <EntitySection
                        title={sectionTitle(section().id)}
                        items={section().items}
                        round={section().layout === 'grid_round'}
                        expanded={tab() !== 'all'}
                        onSeeAll={SECTION_TAB[section().id] ? () => setActiveTab(SECTION_TAB[section().id]!) : undefined}
                        onPick={playItem}
                      />
                    </Match>
                  </Switch>
                )}
              </ForEachId>
              {/* Last, where the results that did not come would have been, so
                  the ones that did come stay where they are. */}
              <Show when={searchError() && !stale()}>
                <CatalogFailed onRetry={retryCatalog} />
              </Show>
            </div>
          </Match>
        </Switch>
      </PrimaryScroll>
    </PageView>
  );
}

/** What is drawn for one id stays while the id does, across answers: a row that
 * is also in the next one keeps its elements, its focus and its artwork, and
 * takes only the facts that changed. */
function ForEachId<T extends { id: string }>(props: { each: readonly T[]; children: (value: Accessor<T>) => JSX.Element }) {
  const byId = createMemo(() => new Map(props.each.map((value) => [value.id, value] as const)));
  return (
    <For each={props.each.map((value) => value.id)}>
      {(id) => props.children(createMemo<T>((shown) => byId().get(id) ?? shown, byId().get(id)!))}
    </For>
  );
}

function CatalogFailed(props: { onRetry: () => void }) {
  return (
    <EmptyState compact tone="danger">
      {tr('search.catalogErrorHint')}{' '}
      <button class={styles.retry} type="button" onClick={() => props.onRetry()}>
        {tr('common.retry')}
      </button>
    </EmptyState>
  );
}

/** Artists, albums or playlists of a search: a rail in "All", whose "See all"
 * switches to that kind; the browse grid once the search is filtered to it. */
function EntitySection(props: {
  title: string;
  items: CatalogItem[];
  round?: boolean;
  expanded: boolean;
  onSeeAll?: () => void;
  onPick: (item: CatalogItem) => void;
}) {
  return (
    <Section title={props.title} action={!props.expanded && props.onSeeAll && props.items.length > 2 ? (
      <Control class={sectionLayout.action} aria-label={`${tr('searchHome.seeAll')}: ${props.title}`} onClick={() => props.onSeeAll?.()}>
        {tr('searchHome.seeAll')}
      </Control>
    ) : undefined}>
      <Rail expanded={props.expanded}>
        <ForEachId each={props.items}>
          {(item) => <EntityCard item={item()} round={props.round} onPick={() => props.onPick(item())} />}
        </ForEachId>
      </Rail>
    </Section>
  );
}

/** A card whose credit can hold artist links: its own link is laid over it. */
function EntityCard(props: { item: CatalogItem; round?: boolean; onPick: () => void }) {
  const tap = createResponsiveTap({ onTap: props.onPick });
  return (
    <div class={mediaCard.frame}>
      <Show when={catalogDestination(props.item)} fallback={<Control class={mediaCard.overlay} aria-label={props.item.title} data-pressable {...tap} />}>
        {(path) => <MusicLink class={mediaCard.overlay} path={path()} label={props.item.title} onMenu={(event) => openCatalogEntityMenu(props.item, event)} />}
      </Show>
      <MediaCardContent title={props.item.title} seed={props.item.id} round={props.round}
        cover={props.item.track_id ? coverUrl(props.item.track_id) : props.item.cover}
        subtitle={<Show when={props.item.type === 'album'} fallback={props.item.subtitle || itemArtist(props.item)}><ArtistLinks music={catalogMusic(props.item)} /></Show>}
        extra={<CatalogCollectionStatus item={props.item} />} />
    </div>
  );
}

function SearchIcon() {
  return (
    <svg viewBox="0 0 24 24" width="17" height="17" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true">
      <circle cx="11" cy="11" r="7" />
      <path d="M21 21l-4.3-4.3" />
    </svg>
  );
}
