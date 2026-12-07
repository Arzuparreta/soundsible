import { splitProps, type JSX, type ParentProps } from 'solid-js';
import { TextControl } from './Control';
import { sectionLayout } from './Section';
import styles from './Stack.module.css';

export type LayoutGap = '2xs' | 'xs' | 'sm' | 'md' | 'lg';

const gapClass: Record<LayoutGap, string> = {
  '2xs': styles.gap2xs,
  xs: styles.gapXs,
  sm: styles.gapSm,
  md: styles.gapMd,
  lg: styles.gapLg,
};

/** Vertical stack spacing children along design gap tokens. */
export function Stack(
  props: ParentProps<JSX.HTMLAttributes<HTMLDivElement> & { gap?: LayoutGap; align?: 'stretch' | 'start' }>,
) {
  const [local, rest] = splitProps(props, ['gap', 'align', 'class', 'children']);
  const cls = () => [
    styles.stack,
    gapClass[local.gap ?? 'md'],
    local.align === 'start' ? styles.alignStart : '',
    local.class ?? '',
  ].filter(Boolean).join(' ');
  return <div {...rest} class={cls()}>{local.children}</div>;
}

/** Wrapping horizontal cluster of pills, actions or metadata items. */
export function Cluster(
  props: ParentProps<JSX.HTMLAttributes<HTMLDivElement> & { gap?: LayoutGap; justify?: 'start' | 'between' }>,
) {
  const [local, rest] = splitProps(props, ['gap', 'justify', 'class', 'children']);
  const cls = () => [
    styles.cluster,
    gapClass[local.gap ?? 'xs'],
    local.justify === 'between' ? styles.between : '',
    local.class ?? '',
  ].filter(Boolean).join(' ');
  return <div {...rest} class={cls()}>{local.children}</div>;
}

/** Bounded surface container using raised/base/elevated surface tokens and hairline borders. */
export function SurfaceCard(
  props: ParentProps<
    JSX.HTMLAttributes<HTMLDivElement> & {
      gap?: LayoutGap;
      tone?: 'raised' | 'base' | 'elevated';
      compact?: boolean;
      muted?: boolean;
    }
  >,
) {
  const [local, rest] = splitProps(props, ['gap', 'tone', 'compact', 'muted', 'class', 'children']);
  const toneClass = () => {
    switch (local.tone ?? 'raised') {
      case 'base': return styles.toneBase;
      case 'elevated': return styles.toneElevated;
      default: return styles.toneRaised;
    }
  };
  const cls = () => [
    styles.surfaceCard,
    toneClass(),
    gapClass[local.gap ?? 'sm'],
    local.compact ? styles.compactCard : '',
    local.muted ? styles.muted : '',
    local.class ?? '',
  ].filter(Boolean).join(' ');
  return <div {...rest} class={cls()}>{local.children}</div>;
}

/** Primary route scrollport below a ViewHeader with consistent gutter and stacked sections. */
export function ScrollBody(
  props: ParentProps<{ ref?: (el: HTMLDivElement) => void; class?: string; 'data-testid'?: string }>,
) {
  return (
    <div
      ref={props.ref}
      class={[sectionLayout.stack, styles.scrollBody, props.class].filter(Boolean).join(' ')}
      data-primary-scroll
      data-testid={props['data-testid']}
    >
      {props.children}
    </div>
  );
}

/** Single-line text field composing TextControl with inset background and hairline tokens. */
export function TextField(props: Omit<JSX.InputHTMLAttributes<HTMLInputElement>, 'type'>) {
  const [local, rest] = splitProps(props, ['class']);
  return <TextControl {...rest} class={[styles.textField, local.class].filter(Boolean).join(' ')} />;
}
