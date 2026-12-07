import { useNavigate, useParams } from '@solidjs/router';
import { For, Show } from 'solid-js';
import { ActionButton } from '../../design/ActionButton';
import { menuIcons, PlayIcon } from '../../design/icons';
import { MediaRow } from '../../design/MediaRow';
import { Section, sectionLayout } from '../../design/Section';
import { openContextMenu } from '../../lib/contextMenu';
import { t } from '../../lib/i18n';
import type { MenuEvent } from '../../lib/menuEvent';
import { navigateBackOr } from '../../lib/scrollHistory';
import { EmptyState } from '../../shell/EmptyState';
import { EntityHero, EntityMenuCover } from '../../shell/EntityHero';
import { EntityBody, EntityPage } from '../../shell/EntityPage';
import { classicPaths } from '../actions';
import { OptionsAction } from '../components';
import { ct } from '../i18n';
import { performersLine, workFacts, workTitle } from '../labels';
import { classicLibrary, deletePlaylist, playlistById, removeFromPlaylist } from '../library';
import { isPending, playPlaylist } from '../playback';
import type { ClassicPlaylist, ClassicPlaylistItem } from '../types';

/** A listener's own programme of works, each in the recording it was added with. */
export default function Playlist() {
  const params = useParams<{ id: string }>();
  const navigate = useNavigate();
  const playlistId = () => decodeURIComponent(params.id || '');
  const playlist = () => playlistById(playlistId());

  return (
    <EntityPage value={playlist()} loading={!classicLibrary.loaded()} failed={classicLibrary.failed()}
      onRetry={() => void classicLibrary.reload()} missing={ct('playlist.missing')}>
      {(p) => {
        const remove = async () => {
          if (await deletePlaylist(p().id)) navigate('/library?tab=playlists', { replace: true });
        };
        const openMenu = () => openContextMenu({
          title: p().name,
          actions: [{ icon: menuIcons.trash(), label: ct('library.deletePlaylist'), danger: true, onSelect: () => void remove() }],
        });
        const cover = () => p().items.find((item) => item.recording?.cover)?.recording?.cover
          ?? p().items.find((item) => item.work?.composer?.portrait_url)?.work?.composer?.portrait_url ?? undefined;
        return (
          <>
            <EntityHero
              name={p().name}
              kind={ct('playlist.kind')}
              back={() => navigateBackOr(navigate, '/library?tab=playlists')}
              backLabel={t('common.back')}
              art={<EntityMenuCover name={p().name} cover={cover()} onOpen={openMenu} />}
              openMenu={openMenu}
              meta={[ct('library.workCount', { count: p().items.length }), p().description ?? '']}
              actions={<>
                <ActionButton tone="primary" icon={<PlayIcon size={16} />} label={t('common.play')}
                  disabled={!p().items.length} busy={isPending(`classic-playlist:${p().id}`)} onClick={() => void playPlaylist(p())} />
                <OptionsAction onOpen={openMenu} />
              </>}
            />
            <EntityBody>
              <Section title={ct('playlist.works')}>
                <Show when={p().items.length} fallback={<EmptyState compact>{ct('playlist.empty')}</EmptyState>}>
                  <div class={sectionLayout.rows}>
                    <For each={p().items}>{(item, index) => <PlaylistItemRow playlist={p()} item={item} index={index()} />}</For>
                  </div>
                </Show>
              </Section>
            </EntityBody>
          </>
        );
      }}
    </EntityPage>
  );
}

function PlaylistItemRow(props: { playlist: ClassicPlaylist; item: ClassicPlaylistItem; index: number }) {
  const navigate = useNavigate();
  const title = () => (props.item.work ? workTitle(props.item.work) : props.item.title || props.item.work_id);
  const subtitle = () => [
    props.item.work ? workFacts(props.item.work) : '',
    props.item.recording ? performersLine(props.item.recording) : '',
  ].filter(Boolean).join(' · ');
  const openMenu = (event?: MenuEvent) => openContextMenu({
    title: title(),
    actions: [
      { icon: menuIcons.play(), label: ct('playlist.playFromHere'), onSelect: () => void playPlaylist(props.playlist, props.index) },
      { icon: menuIcons.album(), label: ct('actions.goToWork'), onSelect: () => navigate(classicPaths.work(props.item.work_id)) },
      { icon: menuIcons.remove(), label: ct('playlist.removeItem'), onSelect: () => void removeFromPlaylist(props.playlist.id, props.item.item_id) },
    ],
  }, event);
  return (
    <MediaRow
      playback
      seed={props.item.item_id}
      title={title()}
      subtitle={subtitle()}
      cover={props.item.recording?.cover ?? props.item.work?.composer?.portrait_url}
      onActivate={() => void playPlaylist(props.playlist, props.index)}
      onMenu={openMenu}
    />
  );
}
