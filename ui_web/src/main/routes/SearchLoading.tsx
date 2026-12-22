import { Match, Switch } from 'solid-js';
import { railLayout } from '../../design/Rail';
import { mediaCard } from '../../design/MediaCard';
import { sectionLayout, SkeletonSection } from '../../design/Section';
import { SkeletonCards, SkeletonRegion, SkeletonRows } from '../../design/Skeleton';
import card from '../components/TopResultCard.module.css';
import type { SearchTab } from './Search';
import search from './Search.module.css';
import styles from './SearchLoading.module.css';

/** What a search draws while its first answer is on the way, in the geometry
 * of the view the active filter will show. */
export function SearchLoading(props: { tab: SearchTab }) {
  return (
    <SkeletonRegion class={search.results}>
      <Switch>
        <Match when={props.tab === 'artist'}>
          <SkeletonSection>
            <SkeletonCards class={railLayout.grid} count={12} shape="round" lines={2} decorative />
          </SkeletonSection>
        </Match>
        <Match when={props.tab === 'album'}>
          <SkeletonSection>
            <SkeletonCards class={railLayout.grid} count={12} lines={3} decorative />
          </SkeletonSection>
        </Match>
        <Match when={props.tab === 'track,library_track'}>
          <SongsSkeleton count={10} />
        </Match>
        <Match when={true}>
          <TopBlockSkeleton />
          <SkeletonSection action>
            <SkeletonCards class={railLayout.rail} cardClass={mediaCard.card} layout="rail" shape="round" lines={2} decorative />
          </SkeletonSection>
          <SkeletonSection action>
            <SkeletonCards class={railLayout.rail} cardClass={mediaCard.card} layout="rail" lines={3} decorative />
          </SkeletonSection>
        </Match>
      </Switch>
    </SkeletonRegion>
  );
}

/** A titled list of songs on its way: a shared song, YouTube results. */
export function SongsSkeleton(props: { count: number }) {
  return (
    <SkeletonSection>
      <div class={sectionLayout.rows}><SkeletonRows count={props.count} decorative /></div>
    </SkeletonSection>
  );
}

/** The top result beside the songs, in `Search.module.css` `.topBlock` and `.shared`. */
function TopBlockSkeleton() {
  return (
    <div class={`${search.topBlock} ${search.shared}`} data-skeleton-top-block aria-hidden="true">
      <SkeletonSection>
        <div class={card.card}>
          <span class={`${styles.bone} ${card.cover}`} />
          <div class={`${card.meta} ${styles.copy}`}>
            <span class={`${styles.bone} ${styles.title}`} />
            <span class={`${styles.bone} ${styles.sub}`} />
          </div>
        </div>
      </SkeletonSection>
      <SongsSkeleton count={4} />
    </div>
  );
}
