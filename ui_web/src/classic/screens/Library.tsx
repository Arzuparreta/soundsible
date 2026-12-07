import { createMemo, createResource, createSignal, For, Match, Show, Switch } from 'solid-js';
import { useNavigate, useSearchParams } from '@solidjs/router';
import Button from '../../design/Button';
import { ChipGroup } from '../../design/ChipGroup';
import { TextControl } from '../../design/Control';
import { PlayIcon, TrashIcon } from '../../design/icons';
import { ListRow } from '../../design/ListRow';
import { Notice } from '../../design/Notice';
import { Section, sectionLayout } from '../../design/Section';
import { Tag } from '../../design/Tag';
import { registerPrimaryScroll } from '../../lib/scrollHistory';
import { reselectPrimaryTab } from '../../lib/tabNavigation';
import { toast } from '../../lib/toast';
import { EmptyState } from '../../shell/EmptyState';
import { ViewHeader } from '../../shell/ViewHeader';
import { classicApi } from '../api';
import { ct } from '../i18n';
import { isPlayableResolution, playClassicRecording } from '../playback';
import { SoundsibleImportPanel } from '../SoundsibleImportPanel';
import type { ClassicPlaylist } from '../types';

type LibraryTab = 'works' | 'recordings' | 'artists' | 'playlists' | 'import';

export default function Library() {
  const navigate = useNavigate();
  const [params, setParams] = useSearchParams();
  const [newPlaylistName, setNewPlaylistName] = createSignal('');
  const [busy, setBusy] = createSignal(false);

  const activeTab = createMemo<LibraryTab>(() => {
    const raw = Array.isArray(params.tab) ? params.tab[0] : params.tab;
    if (raw === 'recordings' || raw === 'artists' || raw === 'playlists' || raw === 'import') return raw;
    return 'works';
  });

  const [library, { refetch }] = createResource(() => classicApi.library());

  const tabs = () => [
    { value: 'works' as const, label: ct('library.tabWorks'), count: library()?.works.length },
    { value: 'recordings' as const, label: ct('library.tabRecordings'), count: library()?.recordings.length },
    {
      value: 'artists' as const,
      label: ct('library.tabArtists'),
      count: (library()?.composers.length || 0) + (library()?.performers.length || 0),
    },
    { value: 'playlists' as const, label: ct('library.tabPlaylists'), count: library()?.playlists.length },
    { value: 'import' as const, label: ct('library.tabImport') },
  ];

  const removeSaved = async (kind: 'work' | 'recording' | 'composer' | 'performer', id: string) => {
    setBusy(true);
    try {
      await classicApi.removeLibraryItem(kind, id);
      await refetch();
    } catch {
      toast.error(ct('app.errorLoad'));
    } finally {
      setBusy(false);
    }
  };

  const handleCreatePlaylist = async () => {
    const name = newPlaylistName().trim();
    if (!name) return;
    setBusy(true);
    try {
      await classicApi.createPlaylist(name);
      setNewPlaylistName('');
      toast.success(ct('library.playlistCreated', { name }));
      await refetch();
    } catch {
      toast.error(ct('app.errorLoad'));
    } finally {
      setBusy(false);
    }
  };

  const handleDeletePlaylist = async (id: string) => {
    setBusy(true);
    try {
      await classicApi.deletePlaylist(id);
      toast.success(ct('library.playlistDeleted'));
      await refetch();
    } catch {
      toast.error(ct('app.errorLoad'));
    } finally {
      setBusy(false);
    }
  };

  const handleRemovePlaylistItem = async (playlistId: string, itemId: string) => {
    setBusy(true);
    try {
      await classicApi.removePlaylistItem(playlistId, itemId);
      await refetch();
    } catch {
      toast.error(ct('app.errorLoad'));
    } finally {
      setBusy(false);
    }
  };

  const handlePlayPlaylist = async (playlist: ClassicPlaylist) => {
    const first = playlist.items[0];
    if (!first) return;
    if (first.recording_id && first.work && first.recording) {
      try {
        const res = await classicApi.resolveRecording(first.recording_id, { workId: first.work_id });
        if (isPlayableResolution(res)) {
          playClassicRecording(first.work, first.recording, res, 0);
          return;
        }
      } catch {
        /* fall through to work navigation */
      }
    }
    navigate(`/work/${encodeURIComponent(first.work_id)}`);
  };

  return (
    <div class="view">
      <ViewHeader
        title={ct('library.title')}
        onTitleTap={() => reselectPrimaryTab('/library')}
        filters={
          <ChipGroup<LibraryTab>
            label={ct('library.title')}
            options={tabs()}
            value={activeTab()}
            onChange={(next) => setParams({ tab: next === 'works' ? undefined : next }, { replace: true })}
          />
        }
      />

      <div
        class={sectionLayout.stack}
        style={{
          flex: '1 1 auto',
          'min-height': 0,
          'overflow-y': 'auto',
          padding: 'var(--space-md) var(--gutter) var(--space-2xl)',
        }}
        ref={(el) => registerPrimaryScroll(el)}
        data-primary-scroll
      >
        <Notice tone="neutral">{ct('library.subtitle')}</Notice>

        <Switch>
          <Match when={activeTab() === 'works'}>
            <Section title={ct('library.tabWorks')}>
              <Show
                when={(library()?.works || []).length > 0}
                fallback={<EmptyState compact>{ct('library.emptyWorks')}</EmptyState>}
              >
                <div class={sectionLayout.rows}>
                  <For each={library()?.works || []}>
                    {(work) => (
                      <ListRow
                        artwork={false}
                        title={work.display_title || work.title}
                        subtitle={[work.composer?.name, work.catalogue_number].filter(Boolean).join(' · ') || undefined}
                        trailing={
                          <Button
                            size="sm"
                            variant="ghost"
                            disabled={busy()}
                            onClick={() => void removeSaved('work', work.id)}
                          >
                            {ct('library.removeItem')}
                          </Button>
                        }
                        onActivate={() => navigate(`/work/${encodeURIComponent(work.id)}`)}
                      />
                    )}
                  </For>
                </div>
              </Show>
            </Section>
          </Match>

          <Match when={activeTab() === 'recordings'}>
            <Section title={ct('library.tabRecordings')}>
              <Show
                when={(library()?.recordings || []).length > 0}
                fallback={<EmptyState compact>{ct('library.emptyRecordings')}</EmptyState>}
              >
                <div class={sectionLayout.rows}>
                  <For each={library()?.recordings || []}>
                    {(rec) => (
                      <ListRow
                        seed={rec.id}
                        cover={rec.cover}
                        title={rec.performers_summary}
                        subtitle={[rec.label, rec.year ? String(rec.year) : ''].filter(Boolean).join(' · ') || undefined}
                        trailing={
                          <Button
                            size="sm"
                            variant="ghost"
                            disabled={busy()}
                            onClick={() => void removeSaved('recording', rec.id)}
                          >
                            {ct('library.removeItem')}
                          </Button>
                        }
                        onActivate={() =>
                          navigate(`/recording/${encodeURIComponent(rec.id)}?workId=${encodeURIComponent(rec.work_id)}`)
                        }
                      />
                    )}
                  </For>
                </div>
              </Show>
            </Section>
          </Match>

          <Match when={activeTab() === 'artists'}>
            <Section title={ct('library.tabArtists')}>
              <Show
                when={(library()?.composers.length || 0) + (library()?.performers.length || 0) > 0}
                fallback={<EmptyState compact>{ct('library.emptyArtists')}</EmptyState>}
              >
                <div class={sectionLayout.rows}>
                  <For each={library()?.composers || []}>
                    {(comp) => (
                      <ListRow
                        round
                        seed={comp.id}
                        cover={comp.portrait_url}
                        title={comp.name}
                        subtitle={comp.epoch}
                        badge={<Tag tone="accent">{ct('composers.title')}</Tag>}
                        trailing={
                          <Button
                            size="sm"
                            variant="ghost"
                            disabled={busy()}
                            onClick={() => void removeSaved('composer', comp.id)}
                          >
                            {ct('library.removeItem')}
                          </Button>
                        }
                        onActivate={() => navigate(`/composer/${encodeURIComponent(comp.id)}`)}
                      />
                    )}
                  </For>
                  <For each={library()?.performers || []}>
                    {(perf) => (
                      <ListRow
                        round
                        seed={perf.id}
                        title={perf.name}
                        subtitle={perf.instrument || perf.role}
                        badge={<Tag tone="neutral">{perf.role}</Tag>}
                        trailing={
                          <Button
                            size="sm"
                            variant="ghost"
                            disabled={busy()}
                            onClick={() => void removeSaved('performer', perf.id)}
                          >
                            {ct('library.removeItem')}
                          </Button>
                        }
                        onActivate={() => navigate(`/performer/${encodeURIComponent(perf.id)}`)}
                      />
                    )}
                  </For>
                </div>
              </Show>
            </Section>
          </Match>

          <Match when={activeTab() === 'playlists'}>
            <Section title={ct('library.tabPlaylists')}>
              <div style={{ display: 'flex', gap: 'var(--space-sm)', 'flex-wrap': 'wrap', 'align-items': 'center' }}>
                <TextControl
                  value={newPlaylistName()}
                  placeholder={ct('library.newPlaylistPlaceholder')}
                  aria-label={ct('library.newPlaylistPlaceholder')}
                  onInput={(e) => setNewPlaylistName(e.currentTarget.value)}
                  style={{
                    flex: '1 1 14rem',
                    'min-height': 'var(--control-h)',
                    padding: '0 var(--space-md)',
                    background: 'var(--bg-inset)',
                    color: 'var(--ink-primary)',
                    border: '1px solid var(--hairline)',
                    'border-radius': 'var(--radius-sm)',
                    font: 'inherit',
                  }}
                />
                <Button
                  variant="primary"
                  disabled={busy() || !newPlaylistName().trim()}
                  onClick={() => void handleCreatePlaylist()}
                >
                  {ct('library.createPlaylist')}
                </Button>
              </div>

              <Show
                when={(library()?.playlists || []).length > 0}
                fallback={<EmptyState compact>{ct('library.emptyPlaylists')}</EmptyState>}
              >
                <div style={{ display: 'flex', 'flex-direction': 'column', gap: 'var(--space-md)' }}>
                  <For each={library()?.playlists || []}>
                    {(pl) => (
                      <div
                        style={{
                          display: 'flex',
                          'flex-direction': 'column',
                          gap: 'var(--space-xs)',
                          padding: 'var(--space-md)',
                          background: 'var(--bg-raised)',
                          border: '1px solid var(--hairline)',
                          'border-radius': 'var(--radius-md)',
                        }}
                      >
                        <ListRow
                          artwork={false}
                          title={pl.name}
                          subtitle={ct('library.worksCount', { count: pl.items.length })}
                          trailing={
                            <div style={{ display: 'flex', gap: 'var(--space-xs)' }}>
                              <Show when={pl.items.length > 0}>
                                <Button size="sm" variant="secondary" onClick={() => void handlePlayPlaylist(pl)}>
                                  <PlayIcon size={16} />
                                  <span>{ct('library.playPlaylist')}</span>
                                </Button>
                              </Show>
                              <Button
                                size="sm"
                                variant="ghost"
                                disabled={busy()}
                                onClick={() => void handleDeletePlaylist(pl.id)}
                              >
                                <TrashIcon size={16} />
                                <span>{ct('library.deletePlaylist')}</span>
                              </Button>
                            </div>
                          }
                        />
                        <For each={pl.items}>
                          {(item) => (
                            <ListRow
                              compact
                              artwork={false}
                              title={item.title || item.work?.display_title || item.work_id}
                              trailing={
                                <Button
                                  size="sm"
                                  variant="ghost"
                                  disabled={busy()}
                                  onClick={() => void handleRemovePlaylistItem(pl.id, item.item_id)}
                                >
                                  {ct('library.removeItem')}
                                </Button>
                              }
                              onActivate={() => navigate(`/work/${encodeURIComponent(item.work_id)}`)}
                            />
                          )}
                        </For>
                      </div>
                    )}
                  </For>
                </div>
              </Show>
            </Section>
          </Match>

          <Match when={activeTab() === 'import'}>
            <Section title={ct('library.tabImport')}>
              <SoundsibleImportPanel onImported={() => void refetch()} />
            </Section>
          </Match>
        </Switch>
      </div>
    </div>
  );
}
