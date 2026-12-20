import { EntityHero, entityLayout } from '../../shell/EntityHero';
import { CollectionEmpty, createCollectionSearch } from '../components/CollectionSearch';
import { trackSearchFields } from '../../lib/librarySearch';
import { collectionId, collectionIndex, resolveCollectionTracks } from '../../lib/collectionIdentity';
import { createEffect, createMemo, createSignal, on, Show } from 'solid-js';
import { useParams, useNavigate } from '@solidjs/router';
import { actions, state, musicLibrary } from '../../stores';
import { player } from '../../stores/player';
import TrackList from '../components/TrackList';
import { CheckIcon, MoreIcon, PlayIcon } from '../../design/icons';
import { CoverImage } from '../../shell/CoverImage';
import { openPlaylistMenu } from '../components/playlistActions';
import { trackCount } from '../../lib/format';
import { formatTotalDuration } from '../lib/releaseFormat';
import { trackCoverUrl } from '../../lib/media';
import { pickPlaylistCoverTrack } from '../../lib/playlists';
import { NEUTRAL_COVER } from '../../lib/cover';
import { t } from '../../lib/i18n';
import { EmptyState } from '../../shell/EmptyState';
import { MusicReorderList } from '../components/MusicReorderList';
import { ActionButton, IconAction } from '../../design/ActionButton';
import { navigateBackOr } from '../../lib/scrollHistory';
import { playlistContext } from '../../lib/playbackContext';
import { PageView } from '../../shell/Page';

export default function PlaylistDetail() {
  const params = useParams();
  const navigate = useNavigate();
  // Solid Router exposes dynamic path segments in their URL-encoded form.
  // Playlist keys use the original display name, so decode the segment before
  // looking it up (e.g. "Road%20Trip" -> "Road Trip").
  const name = createMemo(() => decodeURIComponent(params.name ?? ''));
  const trackIds = createMemo<string[]>(() => state.playlists[name()] ?? []);
  const byId = createMemo(() => collectionIndex(state.collectionItems ?? musicLibrary()));
  const tracks = createMemo(() => resolveCollectionTracks(trackIds(), byId()));

  const search = createCollectionSearch();
  const filteredTracks = search.filter(tracks, trackSearchFields);
  createEffect(on(name, search.reset, { defer: true }));

  const context = () => playlistContext(name(), tracks(), state.librarySettings);
  // The sleeve the playlists grid shows: the cover the user picked, else the
  // first song with artwork.
  const cover = createMemo(() => {
    const track = pickPlaylistCoverTrack(name(), trackIds(), byId(), state.librarySettings);
    return track ? trackCoverUrl(track) : undefined;
  });

  const playAll = () => {
    if (tracks().length > 0) {
      if (player().autoMode.active) {
        // A playlist is one source for the DJ, never a list of requests.
        void player().actions.startDjSelection(tracks(), name());
        return;
      }
      player().actions.playFrom(tracks(), 0, { context: context() });
    }
  };

  const [editing, setEditing] = createSignal(false);
  const canSearch = () => !editing() && tracks().length > 0;
  const openMenu = () =>
    openPlaylistMenu(name(), {
      onEdit: () => setEditing(true),
      onRenamed: (next) => navigate(`/playlists/${encodeURIComponent(next)}`, { replace: true }),
      onDeleted: () => navigate('/playlists', { replace: true }),
    });

  const back = () => navigateBackOr(navigate, '/playlists');
  const duration = () => formatTotalDuration(tracks().reduce((sum, track) => sum + (track.duration ?? 0), 0));
  return (
    <PageView class={entityLayout.collection}>
      <EntityHero name={name()} kind={t('nowPlaying.contextKind.playlist')} compact back={back} backLabel={t('playlistDetail.ariaBack')}
        search={canSearch() ? search.reveal : undefined}
        art={<div class={entityLayout.art} style={{ background: NEUTRAL_COVER }} aria-hidden="true">
          <CoverImage src={cover()} eager />
        </div>}
        meta={[trackCount(trackIds().length), duration()]}
        actions={<>
          <ActionButton tone="primary" icon={<PlayIcon size={16} />} disabled={tracks().length === 0} onClick={playAll}
            label={player().autoMode.active ? t('autoMode.startDj') : t('playlistDetail.play')} />
          <Show when={editing()}>
            <ActionButton icon={<CheckIcon size={16} />} label={t('musicExplorer.done')} onClick={() => setEditing(false)} />
          </Show>
          <IconAction label={t('playlistDetail.ariaOptions')} aria-haspopup="dialog" onClick={openMenu}>
            <MoreIcon size={20} />
          </IconAction>
        </>}
      />
      <Show when={editing()} fallback={<TrackList
        tracks={filteredTracks()}
        context={context()}
        downloadStatus
        loading={state.loading && !tracks().length}
        menu={{
          playlistName: name(),
          onRemoveFromPlaylist: (t) => void actions.removeFromPlaylist(name(), collectionId(t)),
        }}
        empty={<CollectionEmpty source={tracks().length}><EmptyState>{t('playlistDetail.empty')}</EmptyState></CollectionEmpty>}
      />}>
        <MusicReorderList class={entityLayout.body} items={trackIds()} label={(id) => byId().get(id)?.title ?? id}
          render={(id) => <span>{byId().get(id)?.title ?? id}</span>}
          onChange={(ids) => actions.reorderPlaylistTracks(name(), ids)} />
      </Show>
    </PageView>
  );
}
