import { onMount, splitProps, type JSX, type ParentProps } from 'solid-js';
import { registerPrimaryScroll } from '../lib/scrollHistory';
import styles from './Page.module.css';

/** `body`: the gutter and section spacing of a page made of Sections, for a `PrimaryScroll` under a header. */
export const pageLayout = styles;

/**
 * The page frame every route of every product uses. Two parts, always
 * together:
 *
 * - `PageView`: the full-height column (`.view`, styles/app.css). It is bound
 *   to the height of the shell outlet, so whatever sits inside it can scroll.
 * - `PrimaryScroll`: the route's one vertical scroller. It registers itself
 *   with scroll history (lib/scrollHistory.tsx) and carries
 *   `[data-primary-scroll]`, which the app bar, tab reselect and end-of-list
 *   clearance look for.
 *
 * A primary scroller outside a `PageView` grows to the height of its content,
 * never overflows, and its `overscroll-behavior: contain` keeps the wheel and
 * touch scroll from reaching the outlet either: the page does not scroll at
 * all. Routes therefore never write `.view`, `[data-primary-scroll]` or
 * `registerPrimaryScroll` themselves (src/architecture.test.ts).
 */
export function PageView(props: ParentProps<{ class?: string } & JSX.HTMLAttributes<HTMLDivElement>>) {
  const [local, rest] = splitProps(props, ['class', 'children']);
  return <div {...rest} class={local.class ? `view ${local.class}` : 'view'}>{local.children}</div>;
}

export interface PrimaryScrollProps extends Omit<JSX.HTMLAttributes<HTMLDivElement>, 'ref'> {
  /** True once the asynchronous content that sets the page height has rendered. */
  ready?: () => boolean;
  /** Where a fresh visit starts instead of the top (a deep link into the page). */
  landing?: () => number | null;
  ref?: (element: HTMLDivElement) => void;
}

/** The primary scroller around `element`, if it sits in one. */
export function closestPrimaryScroll(element: Element | null | undefined): HTMLElement | null {
  return element?.closest<HTMLElement>('[data-primary-scroll]') ?? null;
}

export function PrimaryScroll(props: ParentProps<PrimaryScrollProps>) {
  const [local, rest] = splitProps(props, ['ready', 'landing', 'ref', 'children']);
  let element!: HTMLDivElement;
  onMount(() => {
    if (!import.meta.env.DEV) return;
    // Only meaningful inside the running shell; component tests render alone.
    if (element.closest('[data-app-outlet]') && !element.parentElement?.closest('.view')) {
      console.error('PrimaryScroll is outside a PageView, so this page cannot scroll.', element);
    }
  });
  return (
    <div
      {...rest}
      ref={(el) => {
        element = el;
        local.ref?.(el);
        registerPrimaryScroll(el, local.ready, local.landing);
      }}
      data-primary-scroll
    >
      {local.children}
    </div>
  );
}

/**
 * The common case: a header (ViewHeader, toolbar) over one scrolling body.
 * `class` styles the scroller; `body` adds the standard gutter and section
 * spacing for pages made of `Section`s.
 */
export function Page(props: ParentProps<PrimaryScrollProps & { header?: JSX.Element; viewClass?: string; body?: boolean }>) {
  const [local, rest] = splitProps(props, ['header', 'viewClass', 'body', 'class', 'children']);
  return (
    <PageView class={local.viewClass}>
      {local.header}
      <PrimaryScroll {...rest} class={[local.body ? styles.body : '', local.class ?? ''].filter(Boolean).join(' ') || undefined}>
        {local.children}
      </PrimaryScroll>
    </PageView>
  );
}
