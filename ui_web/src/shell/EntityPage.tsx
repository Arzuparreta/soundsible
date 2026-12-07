import { Show, type Accessor, type JSX } from 'solid-js';
import { SkeletonRegion, SkeletonRows } from '../design/Skeleton';
import { sectionLayout } from '../design/Section';
import { EmptyState, LoadFailed } from './EmptyState';
import { EntityHeroSkeleton, entityLayout } from './EntityHero';
import { Page } from './Page';

/**
 * The page of one entity that loads before it can be shown: a composer, a
 * work, a recording, a playlist. It owns the three states every such page
 * has, so no product writes them again:
 *
 * - loading: a skeleton of the header and of the rows under it;
 * - failed: the shared "could not load" well with a retry;
 * - loaded: `children(value)`, normally an `EntityHero` and an `EntityBody`.
 *
 * It is a `Page` whose scroller is the entity page frame (`entityLayout.page`).
 */
export function EntityPage<T>(props: {
  value: T | undefined | null;
  loading: boolean;
  failed: boolean;
  onRetry?: () => void;
  /** Shape of the skeleton's artwork: people are round, works and records square. */
  round?: boolean;
  /** Said when loading finished without a value and without an error. */
  missing?: string;
  children: (value: Accessor<T>) => JSX.Element;
}) {
  return (
    <Page class={entityLayout.page} ready={() => !props.loading}>
      <Show when={props.value} fallback={
        <Show when={!props.loading} fallback={
          <SkeletonRegion>
            <EntityHeroSkeleton round={props.round} />
            <div class={entityLayout.body}><SkeletonRows count={6} decorative /></div>
          </SkeletonRegion>
        }>
          <div class={entityLayout.body}>
            <Show when={!props.failed && props.missing} fallback={<LoadFailed onRetry={props.onRetry} />}>
              <EmptyState>{props.missing}</EmptyState>
            </Show>
          </div>
        </Show>
      }>
        {(value) => props.children(value as Accessor<T>)}
      </Show>
    </Page>
  );
}

/** The sections under an entity header, on the page gutter. */
export function EntityBody(props: { children: JSX.Element }) {
  return <div class={`${entityLayout.body} ${sectionLayout.stack}`}>{props.children}</div>;
}
