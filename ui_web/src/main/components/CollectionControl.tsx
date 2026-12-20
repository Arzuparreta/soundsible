import { createEffect, createMemo, createSignal, on, onCleanup, onMount, Show, untrack } from 'solid-js';
import {
  collectionStep, discographyOf, jobReviewCount, jobRunning, saveCollection,
} from '../lib/collection';
import { api } from '../../lib/api';
import { confirmDialog } from '../../lib/confirm';
import { formatBytes } from '../../lib/format';
import { t } from '../../lib/i18n';
import { migrationApi, type MigrationCandidate, type MigrationJob, type MigrationTrack } from '../../lib/migrationApi';
import { openOverlay } from '../../lib/overlay';
import { catalogItemKeys } from '../../lib/playbackIdentity';
import { playerPlatform } from '../../lib/playerPlatform';
import { entitiesBusy, fillEntityCover, isEntitySaved, setEntitySaved, syncSavedEntities, type SavedEntity } from '../../lib/savedEntities';
import { toast } from '../../lib/toast';
import { ownedTrackForItem } from '../../stores';
import type { CatalogItem } from '../../types/music';
import { IconAction } from '../../design/ActionButton';
import { MoreIcon, menuIcons } from '../../design/icons';
import { BookmarkButton } from '../../design/BookmarkButton';
import { openActionMenu, type MenuAction } from '../../design/ActionMenu';
import styles from './CollectionControl.module.css';
import { collectionArrivedCount as arrivedOf, collectionDownloadFraction } from '../lib/collectionState';
import { ProgressRing } from '../../design/ProgressRing';
import { CollectionDownloadView } from './CollectionDownloadView';

/** How often a running download is looked at again. */
const WATCH_MS = 3000;
/** What the engine assumes per second of audio when it sizes a download. */
const BYTES_PER_SECOND = 192_000 / 8;

const downloads = {
  album: { get: api.getAlbumDownload, start: api.startAlbumDownload },
  artist: { get: api.getArtistDownload, start: api.startArtistDownload },
};

/** The bookmark toggle among an artist's or an album's commands. */
export function EntityBookmarkButton(props: { entity: SavedEntity }) {
  onMount(() => void syncSavedEntities());
  const saved = () => isEntitySaved(props.entity);
  const [changing, setChanging] = createSignal(false);
  // A bookmark saved without a picture takes the one this page shows, once per
  // picture: a failed write waits for the next visit instead of looping.
  let offeredCover: string | undefined;
  createEffect(() => {
    const cover = props.entity.cover;
    if (!saved() || !cover || cover === offeredCover) return;
    offeredCover = cover;
    untrack(() => void fillEntityCover(props.entity));
  });
  const toggleSaved = async () => {
    if (changing()) return;
    setChanging(true);
    try {
      await setEntitySaved(props.entity, !saved());
    } finally {
      setChanging(false);
    }
  };
  return (
    <BookmarkButton
      saved={saved()}
      labels={{ save: t('savedEntities.save'), remove: t('savedEntities.remove') }}
      busy={changing()}
      disabled={entitiesBusy() || changing()}
      onToggle={() => void toggleSaved()}
    />
  );
}

/** The options of an artist or an album, and the state of a download of it:
 * a running download marks the button and opens its progress from the menu.
 * Bookmarking lives in EntityBookmarkButton. */
export function CollectionControl(props: { entity: SavedEntity; deezerId?: string; tracklist?: CatalogItem[]; onMenuReady?: (open: () => void) => void; menuActions?: () => MenuAction[] }) {
  onMount(() => {
    void syncSavedEntities();
    props.onMenuReady?.(openMenu);
  });
  const artist = () => props.entity.kind === 'artist';
  const [discography, setDiscography] = createSignal<CatalogItem[] | null>(null);
  const songs = () => (artist() ? discography() ?? [] : props.tracklist ?? []);
  const total = () => songs().length;
  const owned = createMemo(() => songs().filter((item) => ownedTrackForItem(item)).length);
  const [job, setJob] = createSignal<MigrationJob | null>(null);
  const [starting, setStarting] = createSignal(false);
  const [changing, setChanging] = createSignal(false);

  const readDiscography = async (): Promise<CatalogItem[]> => {
    const id = props.deezerId;
    if (!artist() || !id) return songs();
    const known = discography();
    if (known) return known;
    const read = await discographyOf(id);
    if (props.deezerId === id) setDiscography(read);
    return read;
  };

  const refresh = async () => {
    const id = props.deezerId;
    if (!id) return;
    const observed = job();
    try {
      const { job: latest } = await downloads[props.entity.kind].get(id);
      if (props.deezerId === id && job() === observed) {
        setJob(latest);
        // A restored download needs its full tracklist for progress and ownership.
        // A bookmark alone never fetches the artist's discography.
        if (latest && artist()) void readDiscography();
      }
    } catch {
      /* looked at again on the next change */
    }
  };
  createEffect(on(() => props.deezerId, (id) => {
    setJob(null);
    if (!id) return;
    void refresh();
  }));
  createEffect(on(() => props.deezerId, () => setDiscography(null), { defer: true }));
  let watch: number | undefined;
  createEffect(() => {
    window.clearInterval(watch);
    watch = jobRunning(job()) ? window.setInterval(() => void refresh(), WATCH_MS) : undefined;
  });
  onCleanup(() => window.clearInterval(watch));

  const arrived = () => arrivedOf(job());
  const step = () => {
    if (starting()) return 'downloading';
    const currentJob = job();
    // The job can confirm arrival before the library resolves the catalog identities.
    if (currentJob?.state === 'completed' && currentJob.selected_track_count > 0
      && arrived() >= currentJob.selected_track_count) return 'owned';
    return collectionStep({ total: total(), owned: owned(), job: currentJob });
  };

  /** A whole catalogue is worth a look before it lands on the disk. */
  const confirmDownload = () => {
    if (!artist()) return Promise.resolve(true);
    const missing = songs().filter((item) => !ownedTrackForItem(item));
    const seconds = missing.reduce((sum, item) => sum + (item.duration ?? 0), 0);
    return confirmDialog({
      title: t('collectionControl.downloadArtist', { title: props.entity.name }),
      message: t('collectionControl.downloadArtistMessage', { n: missing.length, size: formatBytes(seconds * BYTES_PER_SECOND) }),
      confirmLabel: t('collectionControl.download'),
    });
  };

  const download = async () => {
    const id = props.deezerId;
    if (!id || starting()) return;
    setStarting(true);
    try {
      const list = await readDiscography();
      if (!list.length) {
        toast.error(t('collectionControl.failed'));
        return;
      }
      if (!(await confirmDownload())) return;
      const started = await downloads[props.entity.kind].start(id);
      setJob(started.job);
      playerPlatform()?.trackOfflineDownload?.({ keys: list.flatMap(catalogItemKeys) });
      toast.success(t('collectionControl.started', { title: props.entity.name }));
    } catch {
      toast.error(t('collectionControl.failed'));
    } finally {
      setStarting(false);
    }
  };

  const details = () => openOverlay((close) => (
    <CollectionDownloadSheet title={props.entity.name} job={job} onJob={setJob} close={close} />
  ), { ariaLabel: () => props.entity.name });

  const addSongs = async () => {
    if (changing()) return;
    setChanging(true);
    try {
      const list = await readDiscography();
      if (!list.length) {
        toast.error(t('collectionControl.failed'));
        return;
      }
      await saveCollection(props.entity, list);
    } finally {
      setChanging(false);
    }
  };

  const downloadName = () => artist()
    ? t('collectionControl.downloadArtist', { title: props.entity.name })
    : t('collectionControl.downloadAlbum');

  const statusLabel = () => {
    if (starting()) return t('collection.downloading');
    const counts = job()?.selected_counts;
    const tally = { done: arrived(), total: job()?.selected_track_count ?? total() };
    switch (step()) {
      case 'downloading': return t('collectionControl.downloading', tally);
      case 'review': return t('collectionControl.review', { n: jobReviewCount(job()) });
      case 'missing': return t('collectionControl.missing', { n: counts?.unavailable ?? 0 });
      case 'owned': return t('collectionControl.owned');
      case 'download': return counts?.failed
        ? t('collectionControl.failedCount', { n: counts.failed })
        : t('collectionControl.summary', tally);
    }
  };
  const menuLabel = () => job() || starting()
    ? `${t('savedEntities.options')}: ${statusLabel()}` : t('savedEntities.options');
  const openMenu = () => openActionMenu({
    title: props.entity.name,
    actions: [
      ...(props.menuActions?.() ?? []),
      ...(job() ? [{ icon: menuIcons.download(), label: statusLabel(), onSelect: details }] : []),
      ...(props.deezerId || (props.tracklist?.length ?? 0) > 0 ? [
        { icon: menuIcons.save(), label: t('collectionControl.addSongs'),
          disabled: starting() || changing(), onSelect: () => void addSongs() },
      ] : []),
      ...(props.deezerId && step() !== 'owned' ? [{ icon: menuIcons.download(), label: downloadName(),
        disabled: step() === 'downloading' || changing(), onSelect: () => void download() }] : []),
    ],
  });

  return (
    <>
      <IconAction label={menuLabel()} aria-haspopup="dialog" onClick={openMenu}>
        <MoreIcon size={18} />
        {/* A running job fills the ring; an incomplete job keeps a dot. */}
        <Show when={step() === 'downloading'}>
          <ProgressRing tone="download" class={styles.ring} size="var(--control-h)" progress={starting() ? null : collectionDownloadFraction(job())} />
        </Show>
        <Show when={job() && step() !== 'owned' && step() !== 'downloading'}><span class={styles.activity} aria-hidden="true" /></Show>
      </IconAction>
      <Show when={job() || starting()}><span class={styles.statusAnnouncement} role="status">{statusLabel()}</span></Show>
    </>
  );
}

/** What the download is doing, and the songs that need a hand from you. */
function CollectionDownloadSheet(props: {
  title: string;
  job: () => MigrationJob | null;
  onJob: (job: MigrationJob) => void;
  close: () => void;
}) {
  const [busy, setBusy] = createSignal(false);

  const act = async (work: (id: string) => Promise<{ job: MigrationJob }>) => {
    const id = props.job()?.id;
    if (!id || busy()) return;
    setBusy(true);
    try {
      props.onJob((await work(id)).job);
    } catch {
      toast.error(t('collectionControl.failed'));
    } finally {
      setBusy(false);
    }
  };
  // A decision is acted on at once: a download in progress picks it up before
  // it finishes, and a stopped one is started again for it.
  const decide = (row: MigrationTrack, candidate?: MigrationCandidate) => void act(async (id) => {
    const decided = await migrationApi.decide(id, candidate
      ? { source_key: row.source_key, decision: 'use_candidate', candidate }
      : { source_key: row.source_key, decision: 'skip' });
    if (jobRunning(decided.job)) return decided;
    return migrationApi.control(id, 'resume').catch(() => decided);
  });

  return <CollectionDownloadView title={props.title} job={props.job()} busy={busy()}
    onControl={action => void act(id => migrationApi.control(id, action))} onDecide={decide} />;
}
