import { createEffect, createUniqueId, For, on, onCleanup, Show, type JSX } from 'solid-js';
import type { DiscoveryBrowseItem, DiscoveryBrowseSection } from '../lib/api';
import type { CatalogItem } from '../types/music';
import { t } from '../lib/i18n';
import {
  discoveryBrowseSectionTitle,
  discoveryEntityReason,
  discoveryEntitySubtitle,
  discoveryHasVisible,
  discoveryShelfReason,
  discoveryShelfTitle,
  type DiscoveryTrackShelf,
} from '../lib/searchDiscovery';
import { CoverImage } from './CoverImage';
import { BackIcon } from './icons';
import { Rail, railLayout } from '../design/Rail';
import { SkeletonCards, SkeletonHeading, SkeletonRegion, SkeletonRows } from '../design/Skeleton';
import styles from './SearchDiscovery.module.css';

export interface DiscoveryLink {
  label: string; class: string; children: JSX.Element;
}

/** How many songs a track shelf shows before "See all" opens the whole list. */
const SONGS_PREVIEW = 5;

/** Layout is shared; navigation, collection status and playback belong to its runtime. */
export function SearchDiscoveryView(props: {
  sections: DiscoveryBrowseSection[]; trackShelves: DiscoveryTrackShelf[]; expanded?: string;
  loading: boolean; error: boolean; preparing: boolean; cold?: boolean;
  onBack: () => void; onRetry: () => void;
  renderMore: (section: string, link: DiscoveryLink) => JSX.Element;
  renderEntity: (item: DiscoveryBrowseItem, link: DiscoveryLink) => JSX.Element;
  renderStatus: (item: DiscoveryBrowseItem) => JSX.Element;
  renderSong: (item: CatalogItem) => JSX.Element;
}) {
  let root: HTMLDivElement | undefined;
  let disposed = false;
  onCleanup(() => { disposed = true; });
  // The activated link disappears during expansion. Keep keyboard position
  // inside the new content, and restore its own link when returning home.
  createEffect(on(() => props.expanded, (next, previous) => {
    queueMicrotask(() => {
      if (disposed || !root?.isConnected) return;
      const target = next ? root.querySelector<HTMLElement>('h2')
        : [...root.querySelectorAll<HTMLElement>('[data-discovery-more]')]
          .find(element => element.dataset.discoveryMore === previous)?.querySelector<HTMLElement>('a, button');
      (target ?? root.querySelector<HTMLElement>('h2'))?.focus({ preventScroll: true });
    });
  }, { defer: true }));
  const sections = () => props.sections.filter(section => section.items.length && (!props.expanded || props.expanded === section.id));
  const trackShelves = () => props.trackShelves.filter(shelf => shelf.items.length && (!props.expanded || props.expanded === shelf.id));
  // Judged by what this view draws: an opened section is empty when it is,
  // whatever the rest of the feed holds.
  const hasVisible = () => discoveryHasVisible(props.sections, props.trackShelves, props.expanded);
  const title = (id: string, popular = false) => discoveryBrowseSectionTitle(id, popular);
  const more = (id: string, name: string) => <span data-discovery-more={id}>{props.renderMore(id, { label: `${t('searchHome.seeAll')}: ${name}`, class: styles.more, children: t('searchHome.seeAll') })}</span>;
  const isEntityExpanded = () => props.expanded === 'new_releases' || props.expanded === 'release_radar' || props.expanded === 'artists' || props.expanded === 'albums';
  const isReleaseSection = (id: string) => id === 'new_releases' || id === 'release_radar';
  return <div ref={root} class={styles.home} data-testid="search-discovery">
    <Show when={props.expanded}><button class={styles.back} type="button" onClick={props.onBack}>
      <BackIcon />{t('searchHome.back')}
    </button></Show>
    <Show when={props.loading && !hasVisible()}>
      <SkeletonRegion class={styles.loadingStack}>
        <Show when={props.expanded} fallback={<>
          <div class={styles.section}>
            <SkeletonHeading action />
            <SkeletonCards class={railLayout.rail} cardClass={styles.entity} layout="rail" shape="round" lines={2} decorative />
          </div>
          <div class={styles.section}>
            <SkeletonHeading action />
            <SkeletonCards class={railLayout.rail} cardClass={styles.entity} layout="rail" shape="square" lines={3} decorative />
          </div>
          <div class={styles.section}>
            <SkeletonHeading subtitle action />
            <div class={styles.songs}>
              <SkeletonRows count={5} decorative />
            </div>
          </div>
        </>}>
          <div class={styles.section}>
            <SkeletonHeading />
            <Show when={!isEntityExpanded()} fallback={<SkeletonCards class={railLayout.grid} layout="grid" count={12} shape={props.expanded === 'artists' ? 'round' : 'square'} lines={props.expanded === 'artists' ? 2 : 3} decorative />}>
              <div class={styles.songs}>
                <SkeletonRows count={10} decorative />
              </div>
            </Show>
          </div>
        </Show>
      </SkeletonRegion>
    </Show>
    <Show when={props.cold && !props.expanded && !props.loading && !props.error && !props.preparing && hasVisible()}>
      <p class={styles.coldHint} role="note">{t('searchHome.coldHint')}</p>
    </Show>
    <For each={sections()}>{section => <DiscoveryEntitySection title={title(section.id, section.popular)} items={section.items}
      round={section.id === 'artists'} isNewReleases={isReleaseSection(section.id)} expanded={!!props.expanded}
      more={!props.expanded && section.items.length > 2 ? more(section.id, title(section.id, section.popular)) : undefined}
      renderEntity={props.renderEntity} renderStatus={props.renderStatus} />}</For>
    <For each={trackShelves()}>{shelf => {
      const shelfTitle = () => discoveryShelfTitle(shelf);
      const shelfReason = () => discoveryShelfReason(shelf);
      return <DiscoverySection title={shelfTitle()} subtitle={shelfReason() || undefined}
        actions={!props.expanded && shelf.items.length > SONGS_PREVIEW ? more(shelf.id, shelfTitle()) : undefined}>
        <div class={styles.songs}><For each={props.expanded ? shelf.items : shelf.items.slice(0, SONGS_PREVIEW)}>{props.renderSong}</For></div>
      </DiscoverySection>;
    }}</For>
    <Show when={!props.loading && !hasVisible() && !props.error}>
      <p class={styles.notice} role="status">{t(props.preparing ? 'searchHome.preparing' : props.expanded ? 'searchHome.sectionEmpty' : 'searchHome.empty')}</p>
    </Show>
    <Show when={props.error}><div class={styles.notice} role="status">{t('searchHome.error')}{' '}
      <button type="button" class={styles.retry} onClick={props.onRetry}>{t('common.retry')}</button>
    </div></Show>
  </div>;
}

/** A titled block: heading on the left, its own commands on the right. */
function DiscoverySection(props: { title: string; subtitle?: string; actions?: JSX.Element; children: JSX.Element }) {
  const id = createUniqueId();
  return <section class={styles.section} aria-labelledby={id}>
    <div class={styles.heading}>
      <div class={styles.headingText}>
        <h2 id={id} tabindex="-1">{props.title}</h2>
        <Show when={props.subtitle}><p class={styles.sectionReason}>{props.subtitle}</p></Show>
      </div>
      <div class={styles.actions}>{props.actions}</div>
    </div>
    {props.children}
  </section>;
}

function DiscoveryEntitySection(props: {
  title: string; items: DiscoveryBrowseItem[]; round: boolean; isNewReleases?: boolean; expanded: boolean; more?: JSX.Element;
  renderEntity: (item: DiscoveryBrowseItem, link: DiscoveryLink) => JSX.Element;
  renderStatus: (item: DiscoveryBrowseItem) => JSX.Element;
}) {
  return <DiscoverySection title={props.title} actions={props.more}>
    <Rail expanded={props.expanded}>
      <For each={props.items}>{item => props.renderEntity(item, { label: item.title, class: styles.entity, children: <>
        <span classList={{ [styles.cover]: true, [styles.round]: props.round }}>
          <CoverImage src={item.cover} />
          <Show when={props.isNewReleases && item.is_new}><span class={styles.newBadge}>{t('searchHome.badgeNew')}</span></Show>
        </span>
        <span class={styles.meta}>
          <span class={styles.name}>{item.title}</span>
          <Show when={discoveryEntitySubtitle(item, props.round, { showReleaseDate: props.isNewReleases })}>{subtitle => <span class={styles.subtitle}>{subtitle()}</span>}</Show>
          <Show when={discoveryEntityReason(item, props.round)}>{reason => <span class={styles.reason}>{reason()}</span>}</Show>
          {props.renderStatus(item)}
        </span>
      </> })}</For>
    </Rail>
  </DiscoverySection>;
}
