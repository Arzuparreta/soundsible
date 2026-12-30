import type { MenuEvent } from '../../lib/menuEvent';
import type { MusicLinkIntent } from '../../lib/musicNavigation';
import { actions, savedEntryForKeys } from '../../stores';
import { songStatus } from '../lib/songStatus';
import { player } from '../../stores/player';
import { catalogContextTrack, resolveCatalogTrack } from '../../lib/catalogItem';
import { guardDjPick } from '../../lib/djErrand';
import { savedRecordingEvidence, savedToTrack, savedVideoId } from '../../lib/saved';
import { api } from '../../lib/api';
import { toast } from '../../lib/toast';
import { t } from '../../lib/i18n';
import { openContextMenu } from '../../lib/contextMenu';
import type { CatalogItem, RecommendationContext, SavedEntry, Track } from '../../types/music';
import { buildTrackMenu, collectionRemovalActions, musicLinkActions, queueActions, sendDiscoveryLessFromArtist, sendDiscoveryNotInterested } from './trackActions';
import { openPlaylistPicker } from './PlaylistPicker';
import type { MenuAction } from '../../design/ActionMenu';
import { menuIcons } from '../../design/icons';
import { openPlayOnDevice } from '../../shell/DeviceSheet';
import type { ContextTrack } from '../../lib/playbackQueue';
import { hasPlayerFeature } from '../../lib/playerPlatform';

export interface EntryMenuContext {
  item?: CatalogItem;
  track?: Track;
  music?: MusicLinkIntent;
  recommendation?: RecommendationContext;
  onDownload?: () => void;
  onRadio?: () => void;
  onNotInterested?: () => void;
  onUndoNotInterested?: () => void;
  onLessFromArtist?: (artist: string) => void;
  onUndoLessFromArtist?: (artist: string) => void;
}

function catalogFeedbackPayload(entry: SavedEntry, ctx: EntryMenuContext): Record<string, unknown> {
  const item = ctx.item;
  const extDeezer = item?.external_ids?.deezer_id;
  const keyDeezer = entry.keys.find((key) => key.startsWith('deezer:'))?.slice(7);
  const deezerId = typeof extDeezer === 'string' && extDeezer
    ? extDeezer
    : typeof extDeezer === 'number'
      ? String(extDeezer)
      : keyDeezer;
  const extDeezerArtist = item?.external_ids?.deezer_artist_id;
  const deezerArtistId = typeof extDeezerArtist === 'string' && extDeezerArtist
    ? extDeezerArtist
    : typeof extDeezerArtist === 'number'
      ? String(extDeezerArtist)
      : undefined;
  const extYoutube = item?.external_ids?.youtube_id;
  const youtubeId = typeof extYoutube === 'string' && extYoutube
    ? extYoutube
    : savedVideoId(entry) ?? undefined;
  const extIsrc = item?.external_ids?.isrc;
  const isrc = typeof extIsrc === 'string' && extIsrc ? extIsrc : undefined;
  const extMbid = item?.external_ids?.mbid ?? item?.external_ids?.musicbrainz_id;
  const mbid = typeof extMbid === 'string' && extMbid ? extMbid : undefined;
  return {
    media_type: 'music_track',
    track_id: item?.track_id ?? undefined,
    title: item?.title ?? entry.title,
    artist: item ? (item.artist || item.subtitle || entry.artist) : entry.artist,
    youtube_id: youtubeId,
    deezer_id: deezerId,
    ...(deezerArtistId ? { deezer_artist_id: deezerArtistId } : {}),
    isrc,
    ...(mbid ? { mbid } : {}),
    source: ctx.recommendation?.source,
  };
}

async function resolveEntryTrack(entry: SavedEntry, item?: CatalogItem): Promise<Track | null> {
  if (item) return resolveCatalogTrack(item);
  if (!entry.title || !entry.artist) return null;
  const resolved = await api.resolveCatalogItem({
    artist: entry.artist,
    title: entry.title,
    duration: entry.duration,
    ...savedRecordingEvidence(entry),
  });
  if (!resolved.video_id) return null;
  const base = savedToTrack(entry, new Map());
  if (!base) return null;
  return {
    ...base,
    id: resolved.video_id,
    item_id: resolved.item_id ?? base.item_id,
    originKeys: [...new Set([...entry.keys, `yt:${resolved.video_id}`])],
  };
}

async function startCatalogRadio(entry: SavedEntry, item?: CatalogItem): Promise<void> {
  try {
    const track = await resolveEntryTrack(entry, item);
    if (!track) {
      toast.error(t('search.noPreview'));
      return;
    }
    await player().actions.startRadio(track);
  } catch {
    toast.error(t('search.noPreview'));
  }
}

/** The song an entry stands for before it has been matched to a video: a
 * placeholder the queue, or another device, matches by title and artist when
 * its turn comes. A catalogue row keys it by the row's id, so the match also
 * resolves the row itself. */
function pendingEntryTrack(entry: SavedEntry, item?: CatalogItem): ContextTrack | null {
  if (item) return catalogContextTrack(item);
  if (!entry.title || !entry.artist) return null;
  const base = savedToTrack(entry, new Map());
  if (!base) return null;
  return {
    ...base,
    pendingResolve: { catalogItemId: entry.keys[0], title: entry.title, artist: entry.artist, duration: entry.duration, ...savedRecordingEvidence(entry) },
  };
}

/** Collection operations use the original saved keys, including unresolved
 * catalogue identities. Merely opening a sheet never resolves or saves it. */
export function buildEntryMenu(entry: SavedEntry, ctx: EntryMenuContext = {}): MenuAction[] {
  const song = songStatus(() => entry.keys);
  const owned = song.owned;
  const saved = Boolean(owned) || song.saved;
  const downloading = song.holding === 'downloading';
  const baseTrack = owned ?? ctx.track ?? (savedVideoId(entry) ? savedToTrack(entry, new Map()) : null);
  const track = baseTrack
    ? (!baseTrack.recommendation && ctx.recommendation ? { ...baseTrack, recommendation: ctx.recommendation } : baseTrack)
    : null;
  const list: MenuAction[] = [];
  if (saved) list.push({
    icon: menuIcons.heart(),
    label: t(song.favourite ? 'trackActions.removeFav' : 'trackActions.addFav'),
    onSelect: () => actions.toggleFavourite(entry),
  });
  else list.push({ icon: menuIcons.save(), label: t('collection.save'), onSelect: () => actions.toggleSaved(entry) });
  if (!owned) list.push({
    icon: menuIcons.download(),
    label: t(downloading ? 'collection.downloading' : 'collection.download'), disabled: downloading,
    onSelect: () => { if (ctx.onDownload) ctx.onDownload(); else void actions.downloadSaved(entry); },
  });
  if (track) list.push(...buildTrackMenu(track, {
    collection: false,
    onAddToPlaylist: openPlaylistPicker,
    music: ctx.music,
    onPlayOnDevice: openPlayOnDevice,
    onNotInterested: ctx.onNotInterested,
    onUndoNotInterested: ctx.onUndoNotInterested,
    onLessFromArtist: ctx.onLessFromArtist,
    onUndoLessFromArtist: ctx.onUndoLessFromArtist,
  }));
  const pending = track ? null : pendingEntryTrack(entry, ctx.item);
  if (pending) {
    // The same queue pair `buildTrackMenu` gives a matched song, and under the
    // same rule: a DJ session places songs itself.
    if (!player().autoMode.active) list.push(...queueActions(pending));
    // What a matched song offers for DJ, matching this one only once chosen.
    if (hasPlayerFeature('dj')) list.push({
      icon: menuIcons.changeSession(),
      label: t('musicExplorer.startDjFromSong'),
      onSelect: async () => {
        const pickIsCurrent = guardDjPick();
        const resolved = await resolveEntryTrack(entry, ctx.item).catch(() => null);
        if (!pickIsCurrent()) return;
        if (!resolved) toast.error(t('searchPanel.noResolve'));
        else if (player().autoMode.active) player().actions.startDjSelection([resolved], resolved.title);
        else void player().actions.startDjFromTrack(resolved);
      },
    });
    list.push({ icon: menuIcons.device(), label: t('trackActions.playOnDevice'), onSelect: () => openPlayOnDevice(pending) });
  }
  if (!track && ctx.music) list.push(...musicLinkActions(ctx.music));
  if (ctx.onRadio) {
    const radio = list.findIndex((action) => action.label === t('trackActions.startRadio') || action.label === t('modeChange.startRadio'));
    const action = { icon: menuIcons.similarMusic(), label: t('trackActions.startRadio'), onSelect: ctx.onRadio };
    if (radio >= 0) list[radio] = action; else list.push(action);
  } else if (!track && entry.title && entry.artist) {
    list.push({
      icon: menuIcons.similarMusic(),
      label: t(player().autoMode?.active ? 'modeChange.startRadio' : 'trackActions.startRadio'),
      onSelect: () => void startCatalogRadio(entry, ctx.item),
    });
  }
  if (!track && ctx.recommendation) {
    if (ctx.recommendation.reason) {
      list.push({
        icon: menuIcons.info(),
        label: ctx.recommendation.reason,
        disabled: true,
        onSelect: () => {},
      });
    }
    list.push({
      icon: menuIcons.feedback(),
      label: t('trackActions.notInterested'),
      onSelect: () => void sendDiscoveryNotInterested(catalogFeedbackPayload(entry, ctx), {
        onDismissed: ctx.onNotInterested,
        onUndone: ctx.onUndoNotInterested,
      }),
    });
    const artist = ctx.item?.raw?.artists?.map((name) => name.trim()).find(Boolean)
      || ctx.music?.artists?.map((name) => name.trim()).find(Boolean)
      || (ctx.item ? (ctx.item.artist || ctx.item.subtitle || entry.artist) : entry.artist)?.trim()
      || '';
    if (artist) {
      list.push({
        icon: menuIcons.feedback(),
        label: t('trackActions.lessFromArtist'),
        onSelect: () => void sendDiscoveryLessFromArtist(
          { ...catalogFeedbackPayload(entry, ctx), artist },
          {
            onDismissed: () => ctx.onLessFromArtist?.(artist),
            onUndone: () => ctx.onUndoLessFromArtist?.(artist),
          },
        ),
      });
    }
  }
  if (saved) {
    const held = savedEntryForKeys(entry.keys);
    const target = owned ?? (held && savedToTrack(held, new Map()));
    if (target) list.push(...collectionRemovalActions(target));
    else if (!entry.item_id) list.push({
      icon: menuIcons.remove(), label: t('collection.unsave'), danger: true,
      onSelect: () => actions.toggleSaved(entry),
    });
  }
  return list;
}

export function openEntryMenu(entry: SavedEntry, ctx: EntryMenuContext = {}, event?: MenuEvent): void {
  openContextMenu({ title: entry.title, subtitle: entry.artist, actions: buildEntryMenu(entry, ctx) }, event);
}
