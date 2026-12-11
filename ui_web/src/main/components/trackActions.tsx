import type { MenuEvent } from '../../lib/menuEvent';
import { type MenuAction, type ActionMenuOptions } from '../../design/ActionMenu';
import { openContextMenu } from '../../lib/contextMenu';
import type { Track } from '../../types/music';
import type { ContextTrack } from '../../lib/playbackQueue';
import { actions, isFavouriteTrack, isSavedTrack, state } from '../../stores';
import { songStatus } from '../lib/songStatus';
import { player } from '../../stores/player';
import { savedFromTrack } from '../../lib/saved';
import { shareTrack } from '../../lib/share';
import { confirmDialog } from '../../lib/confirm';
import { collectionRemoval } from '../lib/collectionRemoval';
import { user } from '../../lib/session';
import { artistDestination, albumDestination, navigateMusic, performerNames, trackMusic, type MusicLinkIntent } from '../../lib/musicNavigation';
import { isPodcastTrack } from '../../lib/track';
import { t } from '../../lib/i18n';
import { collectionPolicy } from '../lib/collectionPolicy.generated';
import { api } from '../../lib/api';
import { toast } from '../../lib/toast';
import { menuIcons as icons } from '../../design/icons';
import { canPlayOnDevice } from '../../lib/remotePlayback';
import { hasPlayerFeature, playerPlatform } from '../../lib/playerPlatform';

/**
 * Context for building a track's action menu. Optional callbacks let later
 * phases (playlists, metadata, multi-device) plug their handlers in without
 * this module depending on them — an absent handler simply omits its item.
 */
export interface TrackMenuContext {
  navigate?: (path: string) => void;
  music?: MusicLinkIntent;
  collection?: boolean;
  /** Present when the row lives inside a playlist; enables "remove from playlist". */
  playlistName?: string;
  onAddToPlaylist?: (track: Track) => void;
  onRemoveFromPlaylist?: (track: Track) => void;
  /** Opens the metadata editor, which also owns cover art. */
  onEditMetadata?: (track: Track) => void;
  onPlayOnDevice?: (track: Track) => void;
  /** Inside a DJ session, queue and station actions belong to the DJ. Sending
   * an individual song to another device leaves this session intact. */
  auto?: boolean;
  /** An occurrence in the DJ route. The route decides where the song plays and
   * its own menu moves or drops it, so this leaves out everything that plays,
   * places or deletes it, and keeps what having the song means. */
  inRoute?: boolean;
  onNotInterested?: () => void;
  onUndoNotInterested?: () => void;
  onLessFromArtist?: (artist: string) => void;
  onUndoLessFromArtist?: (artist: string) => void;
}

/** The links a menu offers into the music itself: one entry per performer, then
 * the record it belongs to. Shared, so a saved row that never resolved to a
 * track offers the same wording and the same icons as the track menu beside it
 * — including the bare "Go to artist" a single performer reads better as. */
export function musicLinkActions(music: MusicLinkIntent): MenuAction[] {
  if (music.linkable === false) return [];
  const performers = performerNames(music);
  const list: MenuAction[] = performers.map((name) => ({
    icon: icons.artist(),
    label: performers.length > 1 ? `${t('trackActions.goToArtist')}: ${name}` : t('trackActions.goToArtist'),
    onSelect: () => navigateMusic(artistDestination(music, name)),
  }));
  if (music.album?.trim())
    list.push({ icon: icons.album(), label: t('musicExplorer.openAlbum'), onSelect: () => navigateMusic(albumDestination(music)) });
  return list;
}

/** "Play next" and "Add to queue": the one pair every song menu offers.
 *
 * It takes a song whether or not it has been matched to a video yet. A
 * catalogue row that has not (`pendingResolve`) goes into the queue as it is,
 * and the queue matches it shortly before it plays, so a song found in Discover
 * queues exactly like one in the library. Callers decide only whether the
 * queue applies at all — not inside a DJ session, which places songs itself. */
export function queueActions(track: ContextTrack): MenuAction[] {
  return [
    { icon: icons.playNext(), label: t('trackActions.playNext'), onSelect: () => player().actions.playNext(track) },
    { icon: icons.queue(), label: t('trackActions.addToQueue'), onSelect: () => player().actions.enqueue(track) },
  ];
}

/** Build the action list for a track, given its context. */
export function buildTrackMenu(track: Track, ctx: TrackMenuContext = {}): MenuAction[] {
  const isFav = isFavouriteTrack(track);
  /** Has a file on disk. Not the same question as "is it in the library". */
  const isLibrary = track.source !== 'preview';
  const isSaved = isLibrary || isSavedTrack(track);
  const isPodcast = isPodcastTrack(track);
  const canManagePreview = !isLibrary && !track.podcast_episode_guid;
  const collection = collectionPolicy({
    canWrite: true,
    canSave: ctx.collection !== false && (!isPodcast || canManagePreview),
    saved: isSaved,
    canFavourite: ctx.collection !== false && !isPodcast,
    held: isSaved,
    favourited: isFav,
    canAddToPlaylist: Boolean(ctx.onAddToPlaylist) && !isPodcast,
  });
  const inRoute = ctx.inRoute === true;
  const inAuto = inRoute || ctx.auto === true || player().autoMode.active;
  // A streamed podcast episode plays via a minted token, not a `previewUrl`, so
  // the generic queue can't re-load it — keep it out of queue/playlist flows.
  // Downloaded episodes are real library files and queue fine.
  const queueable = (!isPodcast || isLibrary) && !inAuto;
  const list: MenuAction[] = [];
  if (!inRoute) list.push(...(playerPlatform()?.offlineActions([track]) ?? []));

  if (ctx.auto && !isPodcast && !inRoute) {
    list.push({ icon: icons.playNext(), label: t('musicExplorer.playNow'), onSelect: () => player().actions.playNow(track) });
    list.push({ icon: icons.queue(), label: t('autoMode.dj.routeAction'), onSelect: () => void player().actions.placeAutoTrack(track) });
    list.push({ icon: icons.source(), label: t('musicExplorer.reference'), onSelect: () => player().actions.useAutoTrackAsSource(track) });
  } else if (queueable) {
    list.push(...queueActions(track));
  }
  if (!isPodcast && !inRoute && hasPlayerFeature('dj'))
    list.push({
      icon: icons.changeSession(),
      label: t(player().playback.currentTrack?.id === track.id ? 'musicExplorer.startDjFromCurrent' : 'musicExplorer.startDjFromSong'),
      onSelect: () => {
        if (player().autoMode.active && !ctx.auto) player().actions.startDjSelection([track], track.title);
        else void player().actions.startDjFromTrack(track);
      },
    });
  if (collection.playlist)
    list.push({ icon: icons.playlist(), label: t('trackActions.addToPlaylist'), onSelect: () => ctx.onAddToPlaylist!(track) });
  if (!isPodcast && !inRoute && hasPlayerFeature('radio'))
    list.push({ icon: icons.similarMusic(), label: inAuto ? t('modeChange.startRadio') : t('trackActions.startRadio'), onSelect: () => void player().actions.startRadio(track) });
  list.push(...musicLinkActions(ctx.music ?? trackMusic(track)));
  // The heart only makes sense over songs you have: it marks some of them out
  // from the others. The menu offers saving instead until then.
  if (collection.favourite)
    list.push({
      icon: icons.heart(),
      label: collection.favourite === 'unfavourite' ? t('trackActions.removeFav') : t('trackActions.addFav'),
      onSelect: () => actions.toggleFavouriteTrack(track),
    });
  if (ctx.onEditMetadata && isLibrary && hasPlayerFeature('metadata'))
    list.push({ icon: icons.edit(), label: t('trackActions.editData'), onSelect: () => ctx.onEditMetadata!(track) });
  if (hasPlayerFeature('share')) list.push({ icon: icons.share(), label: t('trackActions.share'), onSelect: () => void shareTrack(track) });
  if (track.recommendation) {
    if (track.recommendation.reason) {
      list.push({
        icon: icons.info(),
        label: track.recommendation.reason,
        disabled: true,
        onSelect: () => {},
      });
    }
    list.push({
      icon: icons.feedback(),
      label: t('trackActions.notInterested'),
      onSelect: () => void sendNotInterested(track, {
        onDismissed: ctx.onNotInterested,
        onUndone: ctx.onUndoNotInterested,
      }),
    });
    if (!isPodcast) {
      const artist = track.artists?.map((name) => name.trim()).find(Boolean) || track.artist?.trim() || '';
      if (artist) {
        list.push({
          icon: icons.feedback(),
          label: t('trackActions.lessFromArtist'),
          onSelect: () => void sendLessFromArtist(track, artist, {
            onDismissed: () => ctx.onLessFromArtist?.(artist),
            onUndone: () => ctx.onUndoLessFromArtist?.(artist),
          }),
        });
      }
    }
  }
  // Having a song and having its bytes are two separate steps, and the menu
  // offers exactly the one the song is standing on.
  // Podcast episodes are excluded — they use a different download flow.
  if (ctx.collection !== false && canManagePreview) {
    const entry = savedFromTrack(track);
    const alreadyOnDisk = state.library.some((t) => t.youtube_id === track.id || t.id === track.id);
    if (collection.save === 'save') {
      list.push({
        icon: icons.save(),
        label: t('collection.save'),
        onSelect: () => actions.toggleSaved(entry),
      });
    }
    if (!alreadyOnDisk) {
      if (songStatus(() => entry.keys).holding === 'downloading') {
        list.push({ icon: icons.download(), label: t('trackActions.downloading'), disabled: true, onSelect: () => {} });
      } else {
        list.push({
          icon: icons.download(),
          label: t('collection.download'),
          onSelect: () => void actions.downloadSaved(entry),
        });
      }
    }
  }
  if (hasPlayerFeature('remote') && ctx.onPlayOnDevice && canPlayOnDevice(track) && !inRoute)
    list.push({ icon: icons.device(), label: t('trackActions.playOnDevice'), onSelect: () => ctx.onPlayOnDevice!(track) });
  if (ctx.playlistName && ctx.onRemoveFromPlaylist)
    list.push({ icon: icons.remove(), label: t('trackActions.removeFromPlaylist'), danger: true, onSelect: () => ctx.onRemoveFromPlaylist!(track) });
  // A DJ route owns its prepared sources. Leave collection removal to browse surfaces.
  if (!inRoute && !isPodcast && collection.save === 'unsave')
    list.push(...collectionRemovalActions(track));
  if (isLibrary && isPodcast && !inRoute)
    list.push({ icon: icons.trash(), label: t('trackActions.deleteFromLibrary'), danger: true, onSelect: () => void confirmDelete(track) });

  return list;
}

async function sendDiscoveryFeedback(
  feedback: 'not_interested' | 'less_from_artist',
  payload: Record<string, unknown>,
  hooks?: { onDismissed?: () => void; onUndone?: () => void },
): Promise<void> {
  try {
    const result = feedback === 'not_interested'
      ? await api.sendDiscoveryFeedback(payload)
      : await api.sendDiscoveryFeedback(payload, feedback);
    if (!result.recorded || !result.event_id) return;
    hooks?.onDismissed?.();
    const eventId = result.event_id;
    toast.action(t('trackActions.feedbackSaved'), t('common.undo'), () => {
      void api.undoDiscoveryFeedback(eventId)
        .then(() => { hooks?.onUndone?.(); })
        .catch(() => {});
    });
  } catch {
    toast.error(t('trackActions.feedbackFailed'));
  }
}

export async function sendDiscoveryNotInterested(
  payload: Record<string, unknown>,
  hooks?: { onDismissed?: () => void; onUndone?: () => void },
): Promise<void> {
  await sendDiscoveryFeedback('not_interested', payload, hooks);
}

export async function sendDiscoveryLessFromArtist(
  payload: Record<string, unknown>,
  hooks?: { onDismissed?: () => void; onUndone?: () => void },
): Promise<void> {
  await sendDiscoveryFeedback('less_from_artist', payload, hooks);
}

function trackFeedbackPayload(track: Track): Record<string, unknown> {
  const deezerId = track.originKeys?.find((key) => key.startsWith('deezer:'))?.slice(7);
  return {
    media_type: isPodcastTrack(track) ? 'podcast_episode' : 'music_track',
    track_id: track.source === 'preview' ? undefined : track.id,
    title: track.title,
    artist: track.artist,
    youtube_id: !isPodcastTrack(track)
      ? track.youtube_id || (track.source === 'preview' ? track.id : undefined)
      : undefined,
    deezer_id: deezerId || undefined,
    ...(track.deezer_artist_id ? { deezer_artist_id: track.deezer_artist_id } : {}),
    isrc: track.isrc ?? undefined,
    ...(track.musicbrainz_id ? { mbid: track.musicbrainz_id } : {}),
    podcast_feed_id: track.podcast_feed_id,
    podcast_episode_id: track.podcast_episode_guid,
    podcast_show_title: isPodcastTrack(track) ? track.artist : undefined,
    source: track.recommendation?.source,
  };
}

async function sendNotInterested(
  track: Track,
  hooks?: { onDismissed?: () => void; onUndone?: () => void },
): Promise<void> {
  await sendDiscoveryNotInterested(trackFeedbackPayload(track), hooks);
}

async function sendLessFromArtist(
  track: Track,
  primaryArtist: string,
  hooks?: { onDismissed?: () => void; onUndone?: () => void },
): Promise<void> {
  await sendDiscoveryLessFromArtist({ ...trackFeedbackPayload(track), artist: primaryArtist }, hooks);
}

export function collectionRemovalActions(track: Track): MenuAction[] {
  const account = user()?.id;
  const activeActions = actions;
  const current = () => user()?.id === account && actions === activeActions;
  const list: MenuAction[] = [];
  if (track.item_id && track.source !== 'preview' && track.can_remove_download) {
    list.push({
      icon: icons.download(), label: t('trackActions.removeDownload'),
      onSelect: () => void confirmRemoval(track, true, current),
    });
  }
  list.push({
    icon: icons.trash(), label: t('trackActions.deleteFromLibrary'), danger: true,
    onSelect: () => void confirmRemoval(track, false, current),
  });
  return list;
}

async function confirmRemoval(track: Track, keepSaved: boolean, current: () => boolean): Promise<void> {
  if (current() && await confirmDialog(collectionRemoval(track, keepSaved), current) && current()) {
    await actions.removeCollectionTrack(track, keepSaved);
  }
}

async function confirmDelete(track: Track): Promise<void> {
  if (await confirmDialog(collectionRemoval(track, false))) await actions.deleteTrack(track.id);
}

/** The full menu definition for a track (for `use:ctxMenu`). */
export function trackMenuOptions(track: Track, ctx: TrackMenuContext = {}): ActionMenuOptions {
  return { title: track.title, subtitle: track.artist, actions: buildTrackMenu(track, ctx) };
}

/** Open the action menu for a track. Pass the triggering event to anchor a
 * cursor popover on desktop (otherwise a bottom sheet). */
export function openTrackMenu(track: Track, ctx: TrackMenuContext = {}, ev?: MenuEvent): void {
  openContextMenu(trackMenuOptions(track, ctx), ev);
}
