import { createSignal, For, Show, type JSX } from 'solid-js';
import { Control } from '../design/Control';
import { ActionBar } from '../design/ActionButton';
import { useAppBar } from '../lib/appBar';
import { coverGradient } from '../lib/cover';
import { t } from '../lib/i18n';
import { createResponsiveTap } from '../lib/responsiveTap';
import { desktopShell } from '../lib/shellLayout';
import type { SearchRevealState } from './SearchReveal';
import { CoverImage } from './CoverImage';
import { BackIcon } from '../design/icons';
import { SkeletonHeading, skeletonBone } from '../design/Skeleton';
import hero from './EntityHero.module.css';

/** The page around an entity header: `page` is its scrollport, `body` holds
 * the sections under the header, `collection` gives a page whose list scrolls
 * on its own the same row insets, `art` frames artwork a page draws itself,
 * `kind` is the line naming what an entity is, wherever one is presented. */
export const entityLayout = { page: hero.page, body: hero.body, collection: hero.collection, art: hero.art, kind: hero.kind };

/**
 * The header of every entity page — artist, album, playlist, podcast — in one
 * reading order: what it is and who made it, then one row of what you can do
 * with it. A filter of the page's list (the songs you own, the episodes you
 * downloaded) closes that row as a chip, and wraps under it when the row is full.
 *
 * Back and the filter field are the page's chrome. On touch the shell's top
 * bar draws them; on desktop they share the row above the artwork, back at
 * one end and the field at the other, as the touch bar has them.
 */
export function EntityHero(props: {
  name: string;
  /** What the entity is: Artist, Album, Single, Playlist, Podcast. */
  kind?: string;
  back: () => void;
  backLabel: string;
  /** Smaller artwork, for a playlist's or a show's long list. */
  compact?: boolean;
  art: JSX.Element;
  /** Who made it, under the name: artist credits, a show's author. */
  credit?: JSX.Element;
  /** Facts under the credit, joined with a middle dot. */
  meta?: readonly string[];
  /** The subject's commands: playback first, then bookmark and options, then a filter chip. */
  actions?: JSX.Element;
  openMenu?: () => void;
  search?: SearchRevealState;
  class?: string;
}) {
  const [heading, setHeading] = createSignal<HTMLElement>();
  useAppBar({ title: () => props.name, back: props.back, backLabel: () => props.backLabel, heading, search: () => props.search });

  const openMenu = () => props.openMenu?.();
  const tap = createResponsiveTap({ onTap: openMenu, onLongPress: openMenu });
  const context = (event: MouseEvent) => { event.preventDefault(); openMenu(); };
  const meta = () => (props.meta ?? []).filter(Boolean);

  return <header class={[hero.header, props.class].filter(Boolean).join(' ')} classList={{ [hero.compact]: props.compact }}>
    <Show when={desktopShell()}>
      <div class={hero.bar}>
        <Control class={hero.back} aria-label={props.backLabel} title={props.backLabel} onClick={() => props.back()}>
          <BackIcon size={20} />
        </Control>
        <Show when={props.search}>{search => <div class={hero.field}>{search().desktopField()}</div>}</Show>
      </div>
    </Show>
    <div class={hero.hero}>
      {props.art}
      <div class={hero.identity}>
        <Show when={props.kind}><span class={hero.kind}>{props.kind}</span></Show>
        <h1 ref={setHeading} class={hero.title}>
          <Show when={props.openMenu} fallback={props.name}>
            <Control class={hero.titleButton} data-testid="collection-header-name"
              aria-haspopup="dialog" title={t('savedEntities.options')} {...tap} onContextMenu={context}>{props.name}</Control>
          </Show>
        </h1>
        <Show when={props.credit}>{credit => <div class={hero.credit}>{credit()}</div>}</Show>
        <Show when={meta().length}>
          <p class={hero.meta}>
            <For each={meta()}>{(part, index) => <>
              <Show when={index() > 0}><span aria-hidden="true">·</span></Show>
              <span>{part}</span>
            </>}</For>
          </p>
        </Show>
      </div>
      <Show when={props.actions}>{actions => <ActionBar class={hero.actions} data-entity-toolbar>{actions()}</ActionBar>}</Show>
    </div>
  </header>;
}

/** The artwork of an artist or an album: pressing or holding it opens the page's options. */
export function EntityMenuCover(props: { name: string; cover?: string; round?: boolean; onOpen?: () => void }) {
  const open = () => props.onOpen?.();
  const tap = createResponsiveTap({ onTap: open, onLongPress: open });
  const image = () => <><CoverImage src={props.cover} eager />
    <Show when={!props.cover}><span class={hero.initial} aria-hidden="true">{(props.name[0] ?? '?').toUpperCase()}</span></Show>
  </>;
  const style = () => ({ background: coverGradient(props.name) });
  return <Show when={props.onOpen}
    fallback={<div class={hero.art} classList={{ [hero.round]: props.round }} style={style()}>{image()}</div>}>
    <Control class={hero.art} classList={{ [hero.round]: props.round }} data-testid="collection-header-cover"
      aria-label={`${t('savedEntities.options')}: ${props.name}`} aria-haspopup="dialog"
      {...tap} onContextMenu={event => { event.preventDefault(); open(); }} style={style()}>{image()}</Control>
  </Show>;
}

/** The entity header while its subject loads: the artwork's place and the name's, nothing a reader could mistake for content. */
export function EntityHeroSkeleton(props: { round?: boolean }) {
  return <header class={hero.header} aria-hidden="true">
    <div class={hero.hero}>
      <div class={`${hero.art} ${skeletonBone}`} classList={{ [hero.round]: props.round }} />
      <div class={hero.identity}><SkeletonHeading subtitle /></div>
    </div>
  </header>;
}
