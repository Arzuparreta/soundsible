import { createSignal, type JSX } from 'solid-js';
import { IconButton } from '../../design/Control';
import { dropTarget } from '../../lib/dragReorder';
import { t } from '../../lib/i18n';
import { CollectionRows, WHOLE_LIST_ROWS } from '../../shell/CollectionView';
import styles from './MusicReorderList.module.css';
import { closestPrimaryScroll } from '../../shell/Page';

/** Explicit edit-mode ordering, shared by playlists and their occurrences. */
export function MusicReorderList<T>(props: {
  items: T[];
  label: (item: T) => string;
  render: (item: T) => JSX.Element;
  onChange: (items: T[]) => Promise<unknown>;
  class?: string;
}) {
  const [busy, setBusy] = createSignal(false);
  const [dragged, setDragged] = createSignal<number | null>(null);
  let listEl: HTMLDivElement | undefined;
  const move = async (from: number, to: number) => {
    if (busy() || from === to || to < 0 || to >= props.items.length) return;
    const next = [...props.items];
    next.splice(to, 0, next.splice(from, 1)[0]);
    setBusy(true);
    try { await props.onChange(next); } finally { setBusy(false); }
  };
  return (
    <div
      ref={listEl}
      class={props.class ? `${styles.list} ${props.class}` : styles.list}
      aria-busy={busy()}
    >
      <CollectionRows
        items={props.items}
        threshold={WHOLE_LIST_ROWS}
        scrollElement={() => closestPrimaryScroll(listEl) ?? listEl ?? null}
        keepMountedIndex={dragged() ?? undefined}
      >
        {(item, index) => (
          <div
            class={styles.editRow}
            draggable={!busy()}
            onDragStart={(event) => {
              setDragged(index());
              event.stopPropagation();
              event.dataTransfer?.setData('text/plain', props.label(item()));
            }}
            {...dropTarget(() => dragged() !== null, (event) => {
              event.stopPropagation();
              const from = dragged()!;
              setDragged(null);
              void move(from, index());
            })}
            onDragEnd={() => { setDragged(null); }}
          >
            <div>{props.render(item())}</div>
            <IconButton
              disabled={busy() || index() === 0}
              label={`${t('musicExplorer.up')}: ${props.label(item())}`}
              onClick={() => void move(index(), index() - 1)}
            >
              ↑
            </IconButton>
            <IconButton
              disabled={busy() || index() === props.items.length - 1}
              label={`${t('musicExplorer.down')}: ${props.label(item())}`}
              onClick={() => void move(index(), index() + 1)}
            >
              ↓
            </IconButton>
          </div>
        )}
      </CollectionRows>
    </div>
  );
}
