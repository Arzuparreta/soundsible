import { desktopShell } from '../../lib/shellLayout';
import { NoCollectionMatches } from '../components/CollectionSearch';
import { EntityHero, entityLayout } from '../../shell/EntityHero';
import { ActionButton, IconAction } from '../../design/ActionButton';
import { Chip } from '../../design/ChipGroup';
import { Control } from '../../design/Control';
import { ListRow } from '../../design/ListRow';
import Button from '../../design/Button';
import { mobileListLayout } from '../../lib/listLayout';
import { MusicListRow } from '../components/MusicListRow';
import { openContextMenu } from '../../lib/contextMenu';
import { MoreIcon, RefreshIcon, SubscribeIcon, menuIcons } from '../../design/icons';
import { HoldingButton } from '../../design/HoldingButton';
import { songHoldingLabels } from '../components/CollectionButton';
import { onCleanup, Show } from 'solid-js';
import { actions, isPlayingEpisode } from '../../stores';
import { episodeStatus } from '../lib/songStatus';
import { t } from '../../lib/i18n';
import styles from './PodcastShow.module.css';
import { neutralCoverStyle } from '../../lib/cover';
import { SkeletonRegion, SkeletonRows } from '../../design/Skeleton';
import { SkeletonSurfaceRows } from '../../design/SkeletonSurfaceRows';
import { EmptyState, LoadFailed } from '../../shell/EmptyState';
import { CollectionRows } from '../../shell/CollectionView';
import { attachPullToRefresh, PULL_ARMED } from '../lib/pullToRefresh';
import { HEADER_ARTWORK, ROW_ARTWORK, podcastArtwork } from '../../lib/podcastArtwork';
import { PageView, PrimaryScroll } from '../../shell/Page';
import { createPodcastShowScreen } from './PodcastShowScreen';

function fmtDur(s?: number): string {
  if (s == null || !Number.isFinite(s) || s <= 0) return '';
  const m = Math.round(s / 60);
  return t('podcastShow.durationMin', { m });
}

function fmtDate(s?: string): string {
  if (!s) return '';
  const d = new Date(s);
  return Number.isNaN(d.getTime()) ? '' : d.toLocaleDateString();
}

export default function PodcastShow() {
  const model = createPodcastShowScreen();
  return <PodcastShowView model={model} />;
}

function PodcastShowView(props: { model: ReturnType<typeof createPodcastShowScreen> }) {
  const {
    params,
    feedUrl,
    sub,
    failed,
    source,
    data,
    refetch,
    refreshing,
    refresh,
    pull,
    setPull,
    show,
    title,
    image,
    onlyDownloaded,
    setOnlyDownloaded,
    scroller,
    setScroller,
    isDownloaded,
    next,
    loadingMore,
    loadMore,
    episodes,
    playEp,
    openEpisodeMenu,
    following,
    follow,
    leaving,
    unsubscribe,
    back,
    search,
    matchingEpisodes,
  } = props.model;

  const showMenu = () => openContextMenu({ title: title(), actions: [
    { icon: <RefreshIcon size={18} />, label: t('podcastShow.refresh'), disabled: refreshing() || !source(), onSelect: () => void refresh() },
    ...(sub() || params.id ? [{ icon: menuIcons.trash(), label: t(leaving() ? 'podcastShow.unsubscribing' : 'podcastShow.unsubscribe'),
      disabled: leaving(), danger: true, onSelect: () => void unsubscribe() }] : []),
  ] });

  return (
    <PageView>
      {/* The pull follows the finger; once let go far enough it holds while
        * the feed is read. */}
      <div
        class={styles.pull}
        classList={{ [styles.pullArmed]: pull().armed, [styles.spinning]: refreshing() && !pull().captured }}
        style={{ height: `${pull().captured ? pull().distance : refreshing() ? PULL_ARMED * 0.75 : 0}px` }}
        data-pulling={pull().captured ? '' : undefined}
        aria-hidden="true"
      >
        <span class={styles.pullIcon} style={{ transform: `rotate(${Math.round((pull().distance / PULL_ARMED) * 270)}deg)` }}>
          <RefreshIcon size={20} />
        </span>
      </div>

      <PrimaryScroll
        ready={() => !data.loading}
        ref={(element) => {
          setScroller(element);
          onCleanup(attachPullToRefresh(element, {
            onPull: setPull,
            onRefresh: () => void refresh(),
            // A closed search gets the first pull. With it open, the next pull
            // can refresh the episode feed as before.
            enabled: () => !data.loading && !refreshing() &&
              (desktopShell() || !episodes().length || search.reveal.expanded()),
          }));
        }}
        class={styles.scroll}
      >
        {/* The show's header scrolls away with its episodes, as an album's
          * does, so a long feed gets the whole height once you are reading. */}
        <EntityHero name={title()} kind={t('nowPlaying.contextKind.podcast')} compact back={back} backLabel={t('podcastShow.ariaBack')}
          search={episodes().length ? search.reveal : undefined}
          class={styles.header}
          art={<div class={entityLayout.art} style={neutralCoverStyle(podcastArtwork(image(), HEADER_ARTWORK))} />}
          credit={show()?.author}
          actions={<>
            <Show when={!sub() && feedUrl()}>
              <ActionButton tone="primary" icon={<SubscribeIcon size={16} />} busy={following()} disabled={following()}
                label={following() ? t('podcasts.subscribing') : t('podcasts.subscribe')} onClick={() => void follow()} />
            </Show>
            <IconAction label={t('songRow.ariaMore')} aria-haspopup="dialog" aria-busy={refreshing() || leaving() || undefined} onClick={showMenu}>
              <MoreIcon size={20} />
            </IconAction>
            <Chip pressed={onlyDownloaded()} onClick={() => setOnlyDownloaded((v) => !v)}>{t('podcastShow.downloadedOnly')}</Chip>
          </>}
        />
        <Show
          when={!data.loading}
          fallback={
            <SkeletonRegion>
              <Show when={!mobileListLayout()} fallback={<SkeletonRows count={8} variant="media" decorative />}>
                <SkeletonSurfaceRows coverClass={styles.epCover} rowClass={styles.ep} count={8} variant="episode" decorative />
              </Show>
            </SkeletonRegion>
          }
        >
          <Show when={episodes().length} fallback={
            <Show when={!failed() && onlyDownloaded()} fallback={
              <Show when={!failed()} fallback={<LoadFailed onRetry={() => void refetch()} />}>
                <EmptyState>{t('podcastShow.empty')}</EmptyState>
              </Show>
            }>
              {/* The filter emptied the list, not the feed: say so, and undo it here. */}
              <EmptyState compact>
                {t('podcastShow.noDownloaded')} <Button variant="secondary" onClick={() => setOnlyDownloaded(false)}>{t('podcastShow.showAll')}</Button>
              </EmptyState>
            </Show>
          }>
          {/* Only the rows in view are built. A show that has run for years
            * lists thousands of episodes, most with artwork of their own, and
            * an async <img> only decodes while mounted in the window (#250). */}
          <Show when={matchingEpisodes().length} fallback={<NoCollectionMatches />}>
          <CollectionRows
            items={matchingEpisodes()}
            scrollElement={scroller}
            rowHeight={mobileListLayout() ? { cssVar: '--row-h', fallback: 56 } : 84}
            measureRows={!mobileListLayout()}
          >
            {(ep) => {
              const id = () => ep().guid || ep().enclosure_url;
              const episode = episodeStatus(() => ({ enclosureUrl: ep().enclosure_url, downloaded: isDownloaded(ep()) }));
              const art = () => podcastArtwork(ep().image || image(), ROW_ARTWORK);
              return (
                <Show when={!mobileListLayout()} fallback={<MusicListRow playback title={ep().title}
                  subtitle={[fmtDate(ep().published), fmtDur(ep().duration_sec)].filter(Boolean).join(' · ')}
                  seed={id()} cover={art()} active={isPlayingEpisode(id())} downloadProgress={episode.downloadProgress}
                  actionLabel={`${t('podcastShow.ariaPlay')}: ${ep().title}`} onActivate={() => playEp(ep())}
                  onMenu={event => openEpisodeMenu(ep(), event)} />}>
                <ListRow
                  trigger="row"
                  class={styles.ep}
                  coverClass={styles.epCover}
                  metaClass={styles.epMeta}
                  titleClass={styles.epTitle}
                  title={ep().title}
                  actionLabel={`${t('podcastShow.ariaPlay')}: ${ep().title}`}
                  seed={id()}
                  cover={art()}
                  active={isPlayingEpisode(id())}
                  onActivate={() => playEp(ep())}
                  onMenu={(event) => openEpisodeMenu(ep(), event)}
                  leading={
                    <Control
                      class={styles.epPlay}
                      aria-label={t('podcastShow.ariaPlay')}
                      onClick={(e) => {
                        e.stopPropagation();
                        playEp(ep());
                      }}
                    >
                      <svg viewBox="0 0 24 24" width="16" height="16" aria-hidden="true">
                        <path fill="currentColor" d="M8 5v14l11-7z" />
                      </svg>
                    </Control>
                  }
                  subtitle={
                    <span class={styles.epSub}>
                      {[fmtDate(ep().published), fmtDur(ep().duration_sec)].filter(Boolean).join(' · ')}
                    </span>
                  }
                  trailing={
                    <HoldingButton
                      class={styles.epDownload}
                      holding={episode.holding}
                      downloadProgress={episode.downloadProgress}
                      labels={songHoldingLabels({ streaming: t('podcastShow.ariaDownload'), owned: t('podcastShow.ariaDownloaded') })}
                      onAct={() => void actions.downloadEpisode(ep(), show())}
                    />
                  }
                />
                </Show>
              );
            }}
          </CollectionRows>
          </Show>
          </Show>
          <Show when={next() != null}>
            <div class={styles.more}>
              <Button variant="secondary" disabled={loadingMore()} aria-busy={loadingMore() || undefined} onClick={() => void loadMore()}>
                {loadingMore() ? t('common.loading') : t('podcastShow.loadMore')}
              </Button>
            </div>
          </Show>
        </Show>
      </PrimaryScroll>
    </PageView>
  );
}
