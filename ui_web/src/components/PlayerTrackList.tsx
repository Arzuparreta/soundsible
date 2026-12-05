import type { MenuEvent } from '../lib/menuEvent';
import { ArtistLinks } from './MusicLinks';
import type { MusicLinkIntent } from '../lib/musicNavigation';
import { playerCompact } from '../lib/playerDock';
import { MusicListRow } from './MusicListRow';
import Button from './Button';
import { CollectionRows } from './CollectionView';
import { ArtworkSurface } from '../design/Artwork';
import { IconButton } from '../design/Control';
import { openContextMenu } from '../lib/contextMenu';
import { coverStyle } from '../lib/cover';
import { t } from '../lib/i18n';
import type { MenuAction } from './ActionMenu';
import { MoreIcon, menuIcons } from './icons';
import type { SavedEntry } from '../types/music';
import { createEffect, createMemo, createSignal, createUniqueId, For, onCleanup, Show, type JSX } from 'solid-js';
import { createResponsiveTap, responsiveTapConstants } from '../lib/responsiveTap';
import { claimHoldGesture, clearTextSelection } from '../lib/holdGesture';
import {
  buildDropSlots,
  containerPointer,
  dropTarget,
  edgeScrollDelta,
  nearestSlot,
  readDragRows,
  type DropSlot,
} from '../lib/dragReorder';
import { vibrate } from '../lib/haptics';
import styles from './PlayerTrackList.module.css';

export interface PlayerTrackListEntry {
  id: string;
  title: string;
  artist: string;
  music?: MusicLinkIntent;
  cover?: string;
  position?: string | number;
  current?: boolean;
  paused?: boolean;
  locked?: boolean;
  /** The join above this row has no transition planned for it any more. */
  stale?: boolean;
  annotation?: string;
  badge?: string;
  onActivate?: () => void;
  trailing?: JSX.Element;
  entry?: SavedEntry;
  menu?: () => MenuAction[];
  onMove?: (direction: -1 | 1) => void;
  canMoveUp?: boolean;
  canMoveDown?: boolean;
  draggable?: boolean;
  onDragStart?: (event: DragEvent) => void;
  before?: JSX.Element;
  onCarry?: () => void;
}

/**
 * Something the list continues into that is not a song of its own — the
 * collection the music was played from, or Autoplay.
 *
 * Drawn in the rows' language (artwork, a name, what it is, a menu) so it reads
 * as part of the same list, but it is never numbered, reordered or played as a
 * row: activating it expands a collection's upcoming songs, or opens the page
 * of one too large to read in the queue.
 */
export interface PlayerTrackListCard {
  id: string;
  title: string;
  /** What the card is, and its state, in words. */
  detail: string;
  seed: string;
  cover?: string;
  /** Drawn over the seeded gradient when there is no artwork. */
  glyph?: JSX.Element;
  /** Present but switched off: drawn quieter, and every control on it still
   * works exactly as it does when it is on. */
  dimmed?: boolean;
  /** The collection's upcoming songs, built only as far as the card shows
   * them. Undefined for what does not expand: generators such as Autoplay, and
   * collections that open their page instead. */
  songs?: { count: number; rows: (limit: number) => PlayerTrackListEntry[] };
  onOpen?: () => void;
  openLabel?: string;
  menu?: () => MenuAction[];
  remove?: { label: string; onSelect: () => void };
  toggle?: { label: string; checked: boolean; onChange: () => void };
}

export interface PlayerTrackListSection {
  id: string;
  label?: string;
  /** What the label means, for the hover of anyone the label alone leaves
   * guessing. */
  hint?: string;
  count?: number;
  entries: PlayerTrackListEntry[];
  /** Drawn instead of rows. A section of cards keeps its full height: it is
   * the lanes of songs above it that give way and scroll. */
  cards?: PlayerTrackListCard[];
}

const sectionHasContent = (section: PlayerTrackListSection) =>
  section.entries.length > 0 || Boolean(section.cards?.length);

/** Above this many rows a lane is given a floor to shrink to, so several long
 * lanes at once cannot squeeze each other down to a sliver. */
const LANE_FLOOR_ROWS = 3;

export interface PlayerTrackListHeadAction {
  label: string;
  title?: string;
  disabled?: boolean;
  onClick: () => void;
}

export function PlayerTrackList(props: {
  title: string;
  count: number;
  sections: PlayerTrackListSection[];
  /** Finite queues can contain the whole library; DJ seams retain their natural layout. */
  virtualize?: boolean;
  /** Plain copy for ordinary empty queues, or a richer status when emptiness
   * itself is a live state such as the DJ building its first route. */
  empty: JSX.Element;
  headAction?: PlayerTrackListHeadAction | PlayerTrackListHeadAction[];
  /** Something dropped on the header. */
  onDrop?: (event: DragEvent) => void;
  /** A row of this list dragged to the seam nearest the pointer, within the
   * lane — or the expanded card — it was picked up from. A seam on either side
   * of the row itself is where it already is, and is not reported. */
  onReorder?: (id: string, slot: DropSlot) => void;
  /** Something from outside the list dropped at the seam nearest the pointer. */
  onDropAtSlot?: (slot: DropSlot, event: DragEvent) => void;
  /** True while a track is being carried by long-press, the touch equivalent
   * of a drag: the same seam indicator should be showing. */
  placing?: boolean;
  setScrollerRef?: (element: HTMLDivElement) => void;
}) {
  const headActions = () => {
    const action = props.headAction;
    return action ? (Array.isArray(action) ? action : [action]) : [];
  };
  const [slot, setSlot] = createSignal<DropSlot | null>(null);
  const [dragging, setDragging] = createSignal(false);
  // Sections rebuild their entry objects when the queue moves. Editing belongs
  // to the occurrence, not to a row instance that disappears after one nudge.
  // How many songs each expanded card shows, by card; a collapsed card is absent.
  const [expandedCards, setExpandedCards] = createSignal<ReadonlyMap<string, number>>(new Map());
  const cardKey = (card: PlayerTrackListCard) => `${card.id}:${card.seed}`;
  const showCardSongs = (card: PlayerTrackListCard, shown: number | null) => setExpandedCards(before => {
    const after = new Map(before);
    if (shown === null) after.delete(cardKey(card));
    else after.set(cardKey(card), shown);
    return after;
  });
  // Only an expanded card builds rows, and only as many as it shows.
  const cardRows = createMemo(() => new Map(props.sections.flatMap(section => section.cards ?? []).flatMap(card => {
    const shown = expandedCards().get(cardKey(card));
    return card.songs && shown ? [[cardKey(card), card.songs.rows(shown)] as const] : [];
  })));
  const [editingId, setEditingId] = createSignal<string | null>(null);
  let rowsEl: HTMLDivElement | undefined;
  createEffect(() => {
    if (editingId() && ![...props.sections.map(section => section.entries), ...cardRows().values()].some((entries) => entries.some((entry) =>
      entry.id === editingId() && !entry.current && !entry.locked))) setEditingId(null);
  });
  const focusRowControl = (id: string, command?: string) => queueMicrotask(() => {
    const row = [...(rowsEl?.querySelectorAll<HTMLElement>('[data-drag-row]') ?? [])]
      .find((row) => row.dataset.dragRow === id);
    const preferred = command ? row?.querySelector<HTMLButtonElement>(`[data-edit-command="${command}"]:not(:disabled)`) : null;
    // Tried in this order, one selector at a time: a selector list would answer
    // in document order instead, and the row's own button comes before its edit
    // controls. Leaving edit mode returns to the occurrence's menu, with the
    // main song button as a fallback for rows that have no menu.
    const fallback = ['[data-edit-command]:not(:disabled)', '[data-row-menu]', '[data-row-main]']
      .reduce<HTMLButtonElement | null>(
        (found, selector) => found ?? row?.querySelector<HTMLButtonElement>(selector) ?? null,
        null,
      );
    (preferred ?? fallback)?.focus();
  });
  const focusRowStart = (id: string) => queueMicrotask(() => {
    [...(rowsEl?.querySelectorAll<HTMLElement>('[data-drag-row]') ?? [])]
      .find((row) => row.dataset.dragRow === id)
      ?.querySelector<HTMLButtonElement>('button:not(:disabled)')?.focus();
  });
  let depth = 0;
  // The row being dragged out of this list, and the lane it may land in. A
  // drag that started anywhere else has no lane, and is placed with
  // `onDropAtSlot`.
  let carried: { id: string; lane: HTMLElement } | null = null;
  let scrollFrame: number | undefined;
  let scrollSpeed = 0;
  // Each lane scrolls itself now, so the element to nudge is whichever one the
  // drag is over — the outer box usually has nothing left to scroll.
  let scrollEl: HTMLElement | undefined;

  const stopEdgeScroll = () => {
    if (scrollFrame !== undefined) cancelAnimationFrame(scrollFrame);
    scrollFrame = undefined;
    scrollSpeed = 0;
    scrollEl = undefined;
  };
  const runEdgeScroll = () => {
    scrollFrame = undefined;
    if (!scrollEl || !scrollSpeed) return;
    scrollEl.scrollTop += scrollSpeed;
    scrollFrame = requestAnimationFrame(runEdgeScroll);
  };
  const endDrag = () => {
    depth = 0;
    setDragging(false);
    setSlot(null);
    stopEdgeScroll();
  };
  onCleanup(stopEdgeScroll);
  const takes = () => Boolean(carried ? props.onReorder : props.onDropAtSlot);
  const seamAt = (id: string): 'before' | 'after' | undefined => {
    const at = slot();
    if (at?.beforeId === id) return 'before';
    return at && !at.beforeId && at.afterId === id ? 'after' : undefined;
  };
  // A card's songs do not scroll by themselves: the list around them does.
  const scrolls = (element: HTMLElement | null | undefined) =>
    element && element.scrollHeight > element.clientHeight ? element : undefined;

  const trackPointer = (event: DragEvent) => {
    if (!rowsEl) return;
    const rows = readDragRows(rowsEl, carried?.lane);
    if (!rows.length) return;
    const next = nearestSlot(buildDropSlots(rows), containerPointer(rowsEl, event.clientY));
    if (next && (next.beforeId !== slot()?.beforeId || next.afterId !== slot()?.afterId)) {
      setSlot(next);
      vibrate(6);
    }
    const lane = carried?.lane ?? (event.target as Element | null)?.closest<HTMLElement>('[data-section-rows]');
    const target = scrolls(lane) ?? rowsEl;
    const bounds = target.getBoundingClientRect();
    scrollEl = target;
    scrollSpeed = edgeScrollDelta(event.clientY, { top: bounds.top, bottom: bounds.bottom });
    if (scrollSpeed && scrollFrame === undefined) scrollFrame = requestAnimationFrame(runEdgeScroll);
    if (!scrollSpeed) stopEdgeScroll();
  };

  return (
    <div class={styles.panel} data-dragging={dragging() || props.placing ? '' : undefined}>
      <header class={styles.head} {...dropTarget(() => Boolean(props.onDrop), (event) => props.onDrop?.(event))}>
        <span class={styles.heading}>
          <h2>{props.title}</h2>
          <span class={styles.count}>{props.count}</span>
        </span>
        <Show when={headActions().length}>
          <span class={styles.headActions}>
            <For each={headActions()}>
              {(action) => (
                <button
                  class={styles.headAction}
                  type="button"
                  title={action.title}
                  disabled={action.disabled}
                  onClick={action.onClick}
                >
                  {action.label}
                </button>
              )}
            </For>
          </span>
        </Show>
      </header>
      <div
        class={styles.rows}
        ref={(element) => { rowsEl = element; props.setScrollerRef?.(element); }}
        onDragStart={(event) => {
          const row = (event.target as Element).closest<HTMLElement>('[data-drag-row]');
          const lane = row?.closest<HTMLElement>('[data-section-rows]');
          if (!row?.dataset.dragRow || !lane) return;
          carried = { id: row.dataset.dragRow, lane };
          // `dragend` fires on the row and bubbles, so one self-removing
          // listener closes out the drag however it ended.
          const done = () => {
            carried = null;
            endDrag();
            window.removeEventListener('dragend', done);
          };
          window.addEventListener('dragend', done);
        }}
        // Cancelling `dragenter` as well as `dragover` is what makes this a
        // drop target in Chromium: see `dropTarget`.
        onDragEnter={(event) => {
          if (!takes()) return;
          event.preventDefault();
          depth += 1;
          setDragging(true);
        }}
        // `dragleave` fires for every child the pointer crosses, so only a
        // matched count of them means the drag has actually left the list.
        onDragLeave={() => {
          if (!takes()) return;
          depth = Math.max(0, depth - 1);
          if (depth === 0) endDrag();
        }}
        onDragOver={(event) => {
          if (!takes()) return;
          event.preventDefault();
          if (carried && event.dataTransfer) event.dataTransfer.dropEffect = 'move';
          trackPointer(event);
        }}
        onDrop={(event) => {
          if (!takes()) return;
          event.preventDefault();
          const target = slot();
          const source = carried;
          carried = null;
          endDrag();
          if (!target) return;
          if (!source) props.onDropAtSlot?.(target, event);
          else if (target.beforeId !== source.id && target.afterId !== source.id) props.onReorder?.(source.id, target);
        }}
      >
        <Show when={props.sections.some(sectionHasContent)} fallback={<div class={styles.empty}>{props.empty}</div>}>
          <KeyedItems items={props.sections} getKey={section => section.id}>
            {(section) => (
              <Show when={sectionHasContent(section())}>
                <section
                  class={styles.section}
                  data-head={section().label ? '' : undefined}
                  data-long={section().entries.length > LANE_FLOOR_ROWS ? '' : undefined}
                  data-cards={section().cards?.length ? '' : undefined}
                  data-section={section().id}
                >
                  <Show when={section().label}>
                    <div class={styles.sectionHead} title={section().hint}>
                      <span>{section().label}</span>
                      <Show when={section().count !== undefined}>
                        <span class={styles.sectionCount}>{section().count}</span>
                      </Show>
                    </div>
                  </Show>
                  <Show when={section().cards?.length} fallback={
                  <PlayerLane virtualize={props.virtualize} entries={section().entries} editingId={editingId()}>
                    {(entry) => <>
                      {entry().before}
                      <PlayerTrackListRow entry={entry()} seam={seamAt(entry().id)}
                        editing={editingId() === entry().id}
                        onEditingChange={(editing) => { const id = entry().id; setEditingId(editing ? id : null); focusRowControl(id); }}
                        onMove={(direction) => { const row = entry(); row.onMove?.(direction); focusRowControl(row.id, direction < 0 ? 'up' : 'down'); }} />
                    </>}
                  </PlayerLane>}>
                    <div class={styles.sectionCards} data-section-cards>
                      <KeyedItems items={section().cards ?? []} getKey={cardKey}>{(card) => <PlayerTrackListCardRow card={card()} rows={cardRows().get(cardKey(card()))}
                        onToggle={() => showCardSongs(card(), expandedCards().has(cardKey(card())) ? null : CARD_PAGE)}
                        onShowMore={() => {
                          const key = cardKey(card());
                          const before = cardRows().get(key)?.length ?? 0;
                          showCardSongs(card(), (expandedCards().get(key) ?? 0) + CARD_PAGE);
                          // The last page takes "Show more" away with it: focus stays in the
                          // list, on the first song that page revealed.
                          const rows = cardRows().get(key) ?? [];
                          if (rows[before] && rows.length >= (card().songs?.count ?? 0)) focusRowStart(rows[before].id);
                        }}
                        editingId={editingId()} seamAt={seamAt}
                        onEditingChange={(id, editing) => { setEditingId(editing ? id : null); focusRowControl(id); }}
                        onMove={(row, direction) => {
                          // Moving the last song shown down takes it past the page: show the
                          // next page with it, so the song being edited stays in sight.
                          const shown = cardRows().get(cardKey(card()));
                          if (direction > 0 && shown?.[shown.length - 1]?.id === row.id) {
                            showCardSongs(card(), (expandedCards().get(cardKey(card())) ?? 0) + CARD_PAGE);
                          }
                          row.onMove?.(direction);
                          focusRowControl(row.id, direction < 0 ? 'up' : 'down');
                        }} />}</KeyedItems>
                    </div>
                  </Show>
                </section>
              </Show>
            )}
          </KeyedItems>
        </Show>
      </div>
    </div>
  );
}

/** Queue updates rebuild descriptors. Reconcile their keys, then read the
 * latest descriptor through an accessor so headers and scrollers retain DOM identity. */
function KeyedItems<T extends object>(props: {
  items: readonly T[];
  getKey: (item: T) => string;
  children: (item: () => T) => JSX.Element;
}) {
  const items = createMemo(() => new Map(props.items.map(item => [props.getKey(item), item])));
  return <For each={[...items().keys()]}>{key =>
    <Show when={items().get(key)}>{item => props.children(item)}</Show>
  }</For>;
}

function PlayerLane(props: {
  virtualize?: boolean;
  entries: PlayerTrackListEntry[];
  editingId: string | null;
  tail?: JSX.Element;
  children: (entry: () => PlayerTrackListEntry) => JSX.Element;
}) {
  const [scroller, setScroller] = createSignal<HTMLDivElement | null>(null);
  return <div ref={setScroller} class={styles.sectionRows} data-section-rows>
    <Show when={props.virtualize} fallback={<For each={props.entries}>{(entry) => props.children(() => entry)}</For>}>
      <CollectionRows items={props.entries} scrollElement={scroller} itemKey={entry => entry.id}
        rowHeight={{ cssVar: '--row-h', fallback: 56 }} measureRows={props.editingId !== null}
        keepMountedIndex={props.entries.findIndex((entry) => entry.id === props.editingId)}>
        {(entry) => props.children(entry)}
      </CollectionRows>
    </Show>
    {props.tail}
  </div>;
}

/** Songs an expanded card shows at first, and adds each time it is asked for
 * more: past this, an open collection pushes everything below it out of reach. */
const CARD_PAGE = 12;

function PlayerTrackListCardRow(props: { card: PlayerTrackListCard;
  /** The rows the card shows; undefined while it is collapsed. */
  rows: PlayerTrackListEntry[] | undefined;
  onToggle: () => void; onShowMore: () => void;
  editingId: string | null; onEditingChange: (id: string, editing: boolean) => void;
  seamAt: (id: string) => 'before' | 'after' | undefined;
  onMove: (entry: PlayerTrackListEntry, direction: -1 | 1) => void }) {
  const contentsId = createUniqueId();
  const expandable = () => props.card.songs !== undefined;
  const expanded = () => expandable() && props.rows !== undefined;
  const label = () => expandable()
    ? t(expanded() ? 'nowPlaying.contextCollapse' : 'nowPlaying.contextExpand', { name: props.card.title })
    : props.card.openLabel ?? props.card.title;
  const openMenu = (event?: MenuEvent) => {
    const actions = props.card.menu?.() ?? [];
    if (actions.length) openContextMenu({ title: props.card.title, subtitle: props.card.detail, actions }, event);
  };
  // The phone has no room for a menu button beside the name: holding the card
  // opens its menu, as holding a song does.
  const tap = createResponsiveTap({
    disabled: () => !expandable() && !props.card.onOpen && !props.card.menu,
    onTap: () => {
      if (expandable()) props.onToggle();
      else if (props.card.onOpen) props.card.onOpen();
      else openMenu();
    },
    get onLongPress() { return props.card.menu ? () => openMenu() : undefined; },
  });
  return (
    <div class={styles.collection}>
    <div
      class={styles.card}
      data-queue-card={props.card.id}
      data-dimmed={props.card.dimmed ? '' : undefined}
      data-mobile={playerCompact() ? '' : undefined}
      onContextMenu={(event) => {
        if (!props.card.menu) return;
        event.preventDefault();
        openMenu(event);
      }}
    >
      <div class={styles.cardMain}>
        <Show when={expandable() || props.card.onOpen || (props.card.menu && !props.card.toggle)}>
          <button
            class={styles.playButton}
            type="button"
            aria-label={label()}
            aria-expanded={expandable() ? expanded() : undefined}
            aria-controls={expandable() ? contentsId : undefined}
            aria-haspopup={!expandable() && !props.card.onOpen ? 'dialog' : undefined}
            data-card-expand={expandable() ? '' : undefined}
            data-card-open={!expandable() && props.card.onOpen ? '' : undefined}
            data-pressable
            onKeyDown={(event) => {
              if (props.card.menu && (event.key === 'ContextMenu' || (event.shiftKey && event.key === 'F10'))) {
                event.preventDefault();
                openMenu();
              }
            }}
            {...tap}
          />
        </Show>
        <span class={styles.cardCover} style={coverStyle(props.card.seed, props.card.cover)} aria-hidden="true">
          <Show when={!props.card.cover && props.card.glyph}>{props.card.glyph}</Show>
        </span>
        <span class={styles.cardMeta}>
          <span class={styles.title}>{props.card.title}</span>
          <span class={styles.cardDetail} data-card-detail>{props.card.detail}</span>
        </span>
      </div>
      <span class={styles.cardControls}>
        <Show when={props.card.toggle}>
          {(toggle) => (
            <button
              type="button"
              class={styles.switch}
              role="switch"
              aria-checked={toggle().checked}
              aria-label={toggle().label}
              data-pressable
              onClick={() => toggle().onChange()}
            >
              <span class={styles.knob} />
            </button>
          )}
        </Show>
        <Show when={props.card.toggle && props.card.menu}>
          <IconButton class={styles.cardExpand} label={label()} aria-haspopup="dialog" onClick={openMenu}>
            <MoreIcon size={16} />
          </IconButton>
        </Show>
        <Show when={expandable()}>
          <button class={styles.cardExpand} type="button" aria-label={label()} aria-expanded={expanded()} aria-controls={contentsId} onClick={props.onToggle}>
            <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true" style={{ transform: expanded() ? 'rotate(180deg)' : undefined }}><path d="m6 9 6 6 6-6" /></svg>
          </button>
        </Show>
        <Show when={props.card.remove}>
          {(remove) => (
            <button class={styles.cardRemove} type="button" aria-label={remove().label} onClick={() => remove().onSelect()}>
              <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true">
                <path d="M6 6l12 12M18 6 6 18" />
              </svg>
            </button>
          )}
        </Show>
      </span>
    </div>
    <Show when={expanded()}>
      <div id={contentsId} class={styles.cardSongs} role="region" aria-label={props.card.title} data-card-songs>
        <Show when={props.rows?.length} fallback={<p class={styles.cardEmpty}>{t('nowPlaying.contextNoUpcoming')}</p>}>
          <PlayerLane entries={props.rows ?? []} editingId={props.editingId} tail={
            <Show when={(props.card.songs?.count ?? 0) > (props.rows?.length ?? 0)}>
              <div class={styles.cardMore}>
                <Button variant="secondary" size="sm" data-card-more onClick={() => props.onShowMore()}>{t('nowPlaying.contextShowMore')}</Button>
              </div>
            </Show>
          }>
            {(entry) => <PlayerTrackListRow entry={entry()} seam={props.seamAt(entry().id)} editing={props.editingId === entry().id}
              onEditingChange={editing => props.onEditingChange(entry().id, editing)} onMove={direction => props.onMove(entry(), direction)} />}
          </PlayerLane>
        </Show>
      </div>
    </Show>
    </div>
  );
}

function PlayerTrackListRow(props: {
  entry: PlayerTrackListEntry;
  /** The drop line, drawn on the row's top edge or, under the last row on
   * screen, on its bottom edge. */
  seam?: 'before' | 'after';
  editing: boolean;
  onEditingChange: (editing: boolean) => void;
  onMove: (direction: -1 | 1) => void;
}) {
  const disabled = () => Boolean(props.entry.current || props.entry.locked || !props.entry.onActivate);
  const tap = createResponsiveTap({
    disabled,
    onTap: () => props.entry.onActivate?.(),
  });
  const openMenu = () => {
    const actions = [...(props.entry.menu?.() ?? [])];
    if (!props.entry.locked && !props.entry.current && (props.entry.onMove || props.entry.onCarry)) actions.unshift({
      icon: menuIcons.move(), label: t('musicList.move'), onSelect: () => props.entry.onMove ? props.onEditingChange(true) : props.entry.onCarry?.(),
    });
    if (actions.length) openContextMenu({ title: props.entry.title, subtitle: props.entry.artist, actions });
  };
  const menuTap = createResponsiveTap({ onTap: (event) => {
    event.stopPropagation();
    openMenu();
  } });
  let carryTimer: number | undefined;
  let carryStart: { x: number; y: number } | null = null;
  let releaseHold: (() => void) | undefined;
  const cancelCarry = () => {
    if (carryTimer !== undefined) window.clearTimeout(carryTimer);
    carryTimer = undefined;
    carryStart = null;
    releaseHold?.();
    releaseHold = undefined;
  };
  onCleanup(cancelCarry);
  return (
    <div
      class={styles.row}
      data-drag-row={props.entry.id}
      // The cued handoff is already loaded: nothing may be inserted in front of
      // it, so the list never draws that seam.
      data-drag-fixed={props.entry.locked ? '' : undefined}
      data-seam={props.seam}
      data-current={props.entry.current ? '' : undefined}
      data-locked={props.entry.locked ? '' : undefined}
      data-stale={props.entry.stale ? '' : undefined}
      draggable={props.entry.draggable}
      onDragStart={props.entry.onDragStart}
      // Keep right-click alongside the visible menu. Mobile rows own their
      // context and hold gestures through MusicListRow.
      onContextMenu={(event) => {
        if (playerCompact()) return;
        event.preventDefault();
        openMenu();
      }}
      onPointerDown={(event) => {
        if ((event.target as Element).closest("a, [data-row-menu]") || playerCompact() || !props.entry.onCarry) return;
        cancelCarry();
        carryStart = { x: event.clientX, y: event.clientY };
        // Touch only: a mouse hold has no selection gesture to head off, and
        // claiming one would cancel a drag-select that starts inside the row.
        if (event.pointerType !== 'mouse') releaseHold = claimHoldGesture();
        carryTimer = window.setTimeout(() => {
          clearTextSelection();
          props.entry.onCarry?.();
        }, 460);
      }}
      // A held finger is never perfectly still. Cancelling on any movement at
      // all made the long press a gesture only a mouse could land.
      onPointerMove={(event) => {
        if (!carryStart) return;
        const slop = responsiveTapConstants.TAP_SLOP;
        if (Math.abs(event.clientX - carryStart.x) > slop || Math.abs(event.clientY - carryStart.y) > slop) {
          cancelCarry();
        }
      }}
      onPointerUp={cancelCarry}
      onPointerCancel={cancelCarry}
    >
      <Show when={!playerCompact()} fallback={<MusicListRow playback title={props.entry.title} subtitle={props.entry.artist} music={props.entry.music}
        seed={props.entry.id} cover={props.entry.cover} index={props.entry.current ? undefined : props.entry.position}
        active={props.entry.current} disabled={disabled() || props.editing} entry={props.entry.entry}
        annotation={props.entry.current && props.entry.paused ? t('musicList.paused') : props.entry.badge ?? props.entry.annotation}
        onActivate={props.entry.onActivate}
        onMenu={props.entry.menu || props.entry.onMove || props.entry.onCarry ? openMenu : undefined}
        editing={props.editing} editControls={<>
          <button type="button" data-edit-command="up" aria-label={t('musicList.moveUp')} disabled={!props.entry.canMoveUp} onClick={() => props.onMove(-1)}>↑</button>
          <button type="button" data-edit-command="down" aria-label={t('musicList.moveDown')} disabled={!props.entry.canMoveDown} onClick={() => props.onMove(1)}>↓</button>
          <button type="button" data-edit-command="done" aria-label={t('musicList.done')} onClick={() => props.onEditingChange(false)}>✓</button>
        </>} />}>
      <div class={styles.main}>
        <button class={styles.playButton} type="button" disabled={disabled()} aria-label={`${props.entry.title} — ${props.entry.artist}`} data-pressable {...tap} />
        <span class={styles.position}>
          <Show when={!props.entry.current} fallback={
            <span class={styles.eq} data-paused={props.entry.paused ? '' : undefined} aria-hidden="true"><i /><i /><i /></span>
          }>
            {props.entry.position ?? ''}
          </Show>
        </span>
        <ArtworkSurface class={styles.cover} seed={props.entry.id} src={props.entry.cover} aria-hidden="true" />
        <span class={styles.meta}>
          <span class={styles.title}>{props.entry.title}</span>
          <ArtistLinks class={styles.artist} music={props.entry.music ?? { artist: props.entry.artist, view: "library" }} />
          <Show when={props.entry.annotation}>
            <small class={styles.annotation}>{props.entry.annotation}</small>
          </Show>
          <Show when={props.entry.badge}>
            <small class={styles.badge}>{props.entry.badge}</small>
          </Show>
        </span>
      </div>
      <Show when={props.entry.trailing || props.entry.menu || props.entry.onMove || props.entry.onCarry}>
        <span class={styles.trailing}>
          <Show when={props.entry.menu || props.entry.onMove || props.entry.onCarry}>
            <button type="button" class={styles.menuButton} data-row-menu data-pressable
              aria-label={`${t('songRow.ariaMore')}: ${props.entry.title}`} aria-haspopup="dialog" {...menuTap}>
              <MoreIcon size={20} />
            </button>
          </Show>
          <Show when={props.entry.trailing}>
            <span class={styles.extra} data-row-extra={props.entry.menu ? 'menu' : undefined}>{props.entry.trailing}</span>
          </Show>
        </span>
      </Show>
      </Show>
    </div>
  );
}
