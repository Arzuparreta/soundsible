import { createUniqueId, Show, type JSX, type ParentProps } from 'solid-js';
import { Dynamic } from 'solid-js/web';
import { t } from '../lib/i18n';
import { Control } from './Control';
import { SkeletonHeading } from './Skeleton';
import styles from './Section.module.css';

/**
 * Classes for the parts a section's host draws itself: `stack` spaces a page's
 * sections, `rows` lines a list of rows up with the heading (their hover
 * surface reaches a little past it), `action` is the quiet "See all" command on
 * a link or a button.
 */
export const sectionLayout = { stack: styles.stack, rows: styles.rows, action: styles.action };

/**
 * One titled block of a page: the heading, an optional note under it, and the
 * section's own command at the far end of the heading line. Every shelf, list
 * and card group on the browse and entity pages is one of these, so they share
 * one type size, one rhythm and one place for "See all".
 */
export function Section(props: ParentProps<{
  title: string;
  /** A glyph before the title naming the kind of collection, e.g. bookmarks. */
  icon?: JSX.Element;
  /** Why the section is there, in one line under the heading. */
  note?: string;
  /** The section's command, e.g. "See all". Draw it with `sectionLayout.action`. */
  action?: JSX.Element;
  class?: string;
  'data-testid'?: string;
}>) {
  const id = createUniqueId();
  return (
    <section class={[styles.section, props.class].filter(Boolean).join(' ')} aria-labelledby={id} data-testid={props['data-testid']}>
      <SectionHeading id={id} title={props.title} icon={props.icon} note={props.note} action={props.action} />
      {props.children}
    </section>
  );
}

/** Compact section headings sit inside a panel that already has a title. */
export function SectionHeading(props: { id: string; title: string; icon?: JSX.Element; note?: string; action?: JSX.Element; compact?: boolean }) {
  return (
    <div class={styles.head} data-compact={props.compact ? '' : undefined}>
      <div class={styles.headText}>
        {/* Focusable so a view that swaps its sections can move focus here. */}
        <Dynamic component={props.compact ? 'h3' : 'h2'} id={props.id} class={styles.title} tabindex="-1">
          <Show when={props.icon} fallback={props.title}>{icon => <><span class={styles.icon}>{icon()}</span><span>{props.title}</span></>}</Show>
        </Dynamic>
        <Show when={props.note}><p class={styles.note}>{props.note}</p></Show>
      </div>
      <Show when={props.action}>{action => <div class={styles.actions}>{action()}</div>}</Show>
    </div>
  );
}

/** A section's "See all" / "Show less", for a section that folds part of its
 * content away in place (a rail, the rest of a list). It names the section
 * for assistive technology and says which element it opens. */
export function ExpandAction(props: { open: boolean; controls: string; section: string; onToggle: () => void }) {
  const label = () => props.open ? t('savedEntities.showLess') : t('searchHome.seeAll');
  return <Control class={styles.action} aria-expanded={props.open} aria-controls={props.controls}
    aria-label={`${label()}: ${props.section}`} onClick={() => props.onToggle()}>{label()}</Control>;
}

/** Where a Section will be: its heading's bones, then the section's own
 * placeholder, in the loaded section's geometry. It lives here rather than
 * with the other skeletons, which load with the shell, while sections load
 * with the pages that have them. */
export function SkeletonSection(props: ParentProps<{ action?: boolean; subtitle?: boolean }>) {
  return <div class={styles.section}>
    <SkeletonHeading action={props.action} subtitle={props.subtitle} />
    {props.children}
  </div>;
}
