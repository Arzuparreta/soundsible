import type { MusicLinkIntent } from '../lib/musicNavigation';
import { playerCompact } from '../lib/playerDock';
import { useProductConfig } from './productConfig';
import Button from '../design/Button';
import { CollectionRows } from './CollectionView';
import { ArtworkSurface } from '../design/Artwork';
import { Control, IconButton } from '../design/Control';
import { MediaRow } from '../design/MediaRow';
import { SectionHeading, sectionLayout } from '../design/Section';
import { openContextMenu } from '../lib/contextMenu';
import type { MenuEvent } from '../lib/menuEvent';
import { t } from '../lib/i18n';
import type { MenuAction } from '../design/ActionMenu';
import { MoreIcon, menuIcons } from '../design/icons';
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
  locked?: boolean;
  /** The join above this row has no transition planned for it any more. */
  stale?: boolean;
  onActivate?: () => void;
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

/** A collection in the queue. Its upcoming songs may expand inline. */
export interface PlayerTrackListCard {
  id: string;
  title: string;
  /** What the card is, and its state, in words. */
  detail: string;
  seed: string;
  cover?: string;
  /** The collection's upcoming songs, built only as far as the card shows them. */
  songs?: { count: number; rows: (limit: number) => PlayerTrackListEntry[] };
  onOpen?: () => void;
  openLabel?: string;
  menu?: () => MenuAction[];
}

export interface PlayerTrackListSection {
  id: string;
  label?: string;
  note?: string;
  action?: TrackListActionProps;
  status?: () => JSX.Element;
  entries: PlayerTrackListEntry[];
  /** Collection rows may stand in for their upcoming songs. */
  cards?: PlayerTrackListCard[];
}

const sectionHasContent = (section: PlayerTrackListSection) =>
  section.entries.length > 0 || Boolean(section.cards?.length) || Boolean(section.status) || Boolean(section.note);

interface TrackListActionProps {
  label: string;
  title?: string;
  accessibleLabel?: string;
  disabled?: boolean;
  onClick: JSX.EventHandler<HTMLButtonElement, MouseEvent>;
}

export function PlayerTrackList(props: {
  title: string;
  count?: number;
  sections: PlayerTrackListSection[];
  /** A queue bounds song rows and uses the same content-first row at every width. */
  queue?: boolean;
  /** Plain copy for ordinary empty queues, or a richer status when emptiness
   * itself is a live state such as the DJ building its first route. */
  empty: JSX.Element;
  headerActions?: JSX.Element;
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
  let heading: HTMLHeadingElement | undefined;
  let rowsEl: HTMLDivElement | undefined;
  createEffect(() => {
    if (editingId() && ![...props.sections.map(section => section.entries), ...cardRows().values()].some((entries) => entries.some((entry) =>
      entry.id === editingId() && !entry.locked))) setEditingId(null);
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
  const runSectionAction = (action: TrackListActionProps, event: Parameters<TrackListActionProps['onClick']>[0]) => {
    const control = event.currentTarget;
    action.onClick(event);
    queueMicrotask(() => {
      if (!control.isConnected && document.activeElement === document.body) heading?.focus({ preventScroll: true });
    });
  };
  let depth = 0;
  // The row being dragged out of this list, and the lane it may land in. A
  // drag that started anywhere else has no lane, and is placed with
  // `onDropAtSlot`.
  let carried: { id: string; lane: HTMLElement } | null = null;
  let scrollFrame: number | undefined;
  let scrollSpeed = 0;
  let pointerY: number | undefined;

  const stopEdgeScroll = () => {
    if (scrollFrame !== undefined) cancelAnimationFrame(scrollFrame);
    scrollFrame = undefined;
    scrollSpeed = 0;
    pointerY = undefined;
  };
  const runEdgeScroll = () => {
    scrollFrame = undefined;
    if (!rowsEl || !scrollSpeed || pointerY === undefined) return;
    rowsEl.scrollTop += scrollSpeed;
    updateSeam(pointerY);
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

  const updateSeam = (clientY: number) => {
    if (!rowsEl) return;
    const rows = readDragRows(rowsEl, carried?.lane);
    const next = rows.length ? nearestSlot(buildDropSlots(rows), containerPointer(rowsEl, clientY)) : null;
    if (next?.beforeId !== slot()?.beforeId || next?.afterId !== slot()?.afterId) {
      setSlot(next);
      if (next) vibrate(6);
    }
  };

  const trackPointer = (event: DragEvent) => {
    if (!rowsEl) return;
    pointerY = event.clientY;
    updateSeam(pointerY);
    scrollSpeed = edgeScrollDelta(pointerY, rowsEl.getBoundingClientRect());
    if (scrollSpeed && scrollFrame === undefined) scrollFrame = requestAnimationFrame(runEdgeScroll);
    if (!scrollSpeed) stopEdgeScroll();
  };

  return (
    <div class={styles.panel} data-dragging={dragging() || props.placing ? '' : undefined}>
      <header class={styles.head} {...dropTarget(() => Boolean(props.onDrop), (event) => props.onDrop?.(event))}>
        <span class={styles.heading}>
          <h2 ref={heading} tabindex="-1">{props.title}</h2>
          <Show when={props.count !== undefined}>
            <span class={styles.count}>{props.count}</span>
          </Show>
        </span>
        <div class={styles.headActions}>
          {props.headerActions}
        </div>
      </header>
      <div
        class={styles.rows}
        data-player-list-scroll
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
            {(section) => {
              const headingId = createUniqueId();
              return (
                <Show when={sectionHasContent(section())}>
                  <section class={styles.section} aria-labelledby={section().label ? headingId : undefined}
                    data-section={section().id}>
                    <Show when={section().label}>{label => <SectionHeading compact id={headingId} title={label()}
                      note={section().note}
                      action={<Show when={section().action}>{action =>
                        <TrackListAction {...action()} compact onClick={event => runSectionAction(action(), event)} />
                      }</Show>} />}
                    </Show>
                    <Show when={section().cards?.length} fallback={<>
                      <PlayerLane scrollElement={props.queue ? () => rowsEl ?? null : undefined}
                        entries={section().entries} editingId={editingId()}>
                        {(entry) => <>
                          {entry().before}
                          <PlayerTrackListRow entry={entry()} shared={props.queue} seam={seamAt(entry().id)}
                            editing={editingId() === entry().id}
                            onEditingChange={(editing) => { const id = entry().id; setEditingId(editing ? id : null); focusRowControl(id); }}
                            onMove={(direction) => { const row = entry(); row.onMove?.(direction); focusRowControl(row.id, direction < 0 ? 'up' : 'down'); }} />
                        </>}
                      </PlayerLane>
                      {/* What the section is waiting for, until its first songs land. */}
                      <Show when={section().entries.length === 0 && section().status}>
                        {renderStatus => (
                          <div class={styles.sectionStatus} role="status" aria-live="polite" aria-busy="true">
                            {renderStatus()()}
                          </div>
                        )}
                      </Show>
                    </>}>
                      <div class={styles.sectionCards}>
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
              );
            }}
          </KeyedItems>
        </Show>
      </div>
    </div>
  );
}

export function TrackListAction(props: TrackListActionProps & { compact?: boolean }) {
  return (
    <Control class={props.compact ? sectionLayout.action : styles.headAction} title={props.title}
      aria-label={props.accessibleLabel} disabled={props.disabled} onClick={props.onClick}>
      {props.label}
    </Control>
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
  scrollElement?: () => HTMLElement | null;
  entries: PlayerTrackListEntry[];
  editingId: string | null;
  tail?: JSX.Element;
  children: (entry: () => PlayerTrackListEntry) => JSX.Element;
}) {
  return <div data-section-rows>
    <Show when={props.scrollElement} fallback={<For each={props.entries}>{(entry) => props.children(() => entry)}</For>}>
      <CollectionRows items={props.entries} scrollElement={props.scrollElement} itemKey={entry => entry.id}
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
  return (
    <div class={styles.collection}>
      <div data-queue-card={props.card.id}>
        <MediaRow title={props.card.title} subtitle={props.card.detail} seed={props.card.seed} cover={props.card.cover}
          actionLabel={label()} disclosure={expandable() ? { expanded: expanded(), controls: contentsId } : undefined}
          onActivate={expandable() ? props.onToggle : props.card.onOpen}
          onMenu={props.card.menu ? openMenu : undefined} />
      </div>
      <Show when={expandable()}>
        <div id={contentsId} hidden={!expanded()} class={styles.cardSongs} role="region" aria-label={props.card.title}
          data-card-songs={expanded() ? '' : undefined}>
          <Show when={expanded()}>
            <Show when={props.rows?.length} fallback={<p class={styles.cardEmpty}>{t('nowPlaying.contextNoUpcoming')}</p>}>
              <PlayerLane entries={props.rows ?? []} editingId={props.editingId} tail={
                <Show when={(props.card.songs?.count ?? 0) > (props.rows?.length ?? 0)}>
                  <div class={styles.cardMore}>
                    <Button variant="secondary" size="sm" data-card-more onClick={() => props.onShowMore()}>{t('nowPlaying.contextShowMore')}</Button>
                  </div>
                </Show>
              }>
                {(entry) => <PlayerTrackListRow entry={entry()} shared seam={props.seamAt(entry().id)} editing={props.editingId === entry().id}
                  onEditingChange={editing => props.onEditingChange(entry().id, editing)} onMove={direction => props.onMove(entry(), direction)} />}
              </PlayerLane>
            </Show>
          </Show>
        </div>
      </Show>
    </div>
  );
}

function PlayerTrackListRow(props: {
  entry: PlayerTrackListEntry;
  shared?: boolean;
  /** The drop line, drawn on the row's top edge or, under the last row on
   * screen, on its bottom edge. */
  seam?: 'before' | 'after';
  editing: boolean;
  onEditingChange: (editing: boolean) => void;
  onMove: (direction: -1 | 1) => void;
}) {
  const config = useProductConfig();
  const disabled = () => Boolean(props.entry.locked || !props.entry.onActivate);
  const tap = createResponsiveTap({
    disabled,
    onTap: () => props.entry.onActivate?.(),
  });
  const openMenu = (event?: MenuEvent) => {
    const actions = [...(props.entry.menu?.() ?? [])];
    if (!props.entry.locked && (props.entry.onMove || props.entry.onCarry)) actions.unshift({
      icon: menuIcons.move(), label: t('musicList.move'), onSelect: () => props.entry.onMove ? props.onEditingChange(true) : props.entry.onCarry?.(),
    });
    if (actions.length) openContextMenu({ title: props.entry.title, subtitle: props.entry.artist, actions }, event);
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
      data-shared-row={props.shared || playerCompact() ? '' : undefined}
      data-locked={props.entry.locked ? '' : undefined}
      data-stale={props.entry.stale ? '' : undefined}
      draggable={props.entry.draggable}
      onDragStart={props.entry.onDragStart}
      // Keep right-click alongside the visible menu. Mobile rows own their
      // context and hold gestures through MusicListRow.
      onContextMenu={(event) => {
        if (props.shared || playerCompact()) return;
        event.preventDefault();
        openMenu(event);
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
      <Show
        when={!props.shared && !playerCompact()}
        fallback={
          config.player.renderQueueEntryRow
            ? config.player.renderQueueEntryRow({
              entry: props.entry,
              shared: props.shared,
              disabled: disabled(),
              editing: props.editing,
              onEditingChange: props.onEditingChange,
              onMove: props.onMove,
              onOpenMenu: openMenu,
            })
            : (
              <MediaRow
                playback
                title={props.entry.title}
                subtitle={props.entry.artist}
                music={props.entry.music}
                seed={props.entry.id}
                cover={props.entry.cover}
                index={props.entry.position}
                disabled={disabled() || props.editing}
                entry={props.entry.entry}
                onActivate={props.entry.onActivate}
                onMenu={props.entry.menu || props.entry.onMove || props.entry.onCarry ? openMenu : undefined}
                editing={props.editing}
                editControls={<>
                  <Control data-edit-command="up" aria-label={t('musicList.moveUp')} disabled={!props.entry.canMoveUp} onClick={() => props.onMove(-1)}>↑</Control>
                  <Control data-edit-command="down" aria-label={t('musicList.moveDown')} disabled={!props.entry.canMoveDown} onClick={() => props.onMove(1)}>↓</Control>
                  <Control data-edit-command="done" aria-label={t('musicList.done')} onClick={() => props.onEditingChange(false)}>✓</Control>
                </>}
              />
            )
        }
      >
        <div class={styles.main}>
          <Control class={styles.playButton} disabled={disabled()} aria-label={props.entry.title + ' — ' + props.entry.artist}
            data-pressable {...tap} />
          <span class={styles.position}>{props.entry.position}</span>
          <ArtworkSurface class={styles.cover} seed={props.entry.id} src={props.entry.cover} aria-hidden="true" />
          <span class={styles.meta}>
            <span class={styles.title}>{props.entry.title}</span>
            {config.player.renderQueueEntrySubtitle
              ? config.player.renderQueueEntrySubtitle(props.entry)
              : <span class={styles.artist}>{props.entry.artist}</span>}
          </span>
        </div>
        <Show when={props.entry.menu || props.entry.onMove || props.entry.onCarry}>
          <span class={styles.trailing}>
            <IconButton class={styles.menuButton} data-row-menu data-pressable
              label={t('songRow.ariaMore') + ': ' + props.entry.title} aria-haspopup="dialog" {...menuTap}>
              <MoreIcon size={20} />
            </IconButton>
          </span>
        </Show>
      </Show>
    </div>
  );
}
