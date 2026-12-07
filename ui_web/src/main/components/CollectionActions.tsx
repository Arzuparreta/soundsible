import { createSignal } from 'solid-js';
import { player } from '../../stores/player';
import { useCatalogCollection } from '../../lib/catalogItem';
import { t } from '../../lib/i18n';
import type { CatalogItem, Track } from '../../types/music';
import { ActionButton } from '../../design/ActionButton';
import { PlayIcon } from '../../design/icons';

/** A collection page's primary button during a DJ session: a collection is one
 * source for the DJ, so pressing it starts a new session from that collection.
 * Catalog songs are matched first, with the same resolver song rows use. */
export function CollectionActions(props: {
  title: string;
  tracks?: Track[];
  items?: CatalogItem[];
}) {
  const [busy, setBusy] = createSignal(false);
  const count = () => props.items?.length ?? props.tracks?.length ?? 0;
  const start = async () => {
    if (busy()) return;
    const epoch = player().actions.beginAutoSessionChange();
    setBusy(true);
    try {
      if (props.items) await useCatalogCollection(props.items, props.title, 'start', undefined, () => true, epoch);
      else player().actions.startDjSelection(props.tracks ?? [], props.title);
    } finally { setBusy(false); }
  };
  return (
    <ActionButton tone="primary" icon={<PlayIcon size={16} />} busy={busy()} disabled={busy() || !count()}
      label={busy() ? t('collection.resolving') : t('autoMode.startDj')} onClick={() => void start()} />
  );
}
