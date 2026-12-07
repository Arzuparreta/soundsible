import { createSignal, For, Show } from 'solid-js';
import Button from '../design/Button';
import { ListRow } from '../design/ListRow';
import { Notice } from '../design/Notice';
import { Tag } from '../design/Tag';
import { toast } from '../lib/toast';
import { classicApi } from './api';
import { ct } from './i18n';
import type { ClassicImportPreview } from './types';

export function SoundsibleImportPanel(props: { onImported?: () => void }) {
  const [preview, setPreview] = createSignal<ClassicImportPreview | null>(null);
  const [scanning, setScanning] = createSignal(false);
  const [importing, setImporting] = createSignal(false);

  const scan = async () => {
    setScanning(true);
    try {
      const res = await classicApi.previewSoundsibleImport();
      setPreview(res);
    } catch {
      toast.error(ct('app.errorLoad'));
    } finally {
      setScanning(false);
    }
  };

  const applyImport = async (workIds?: string[], playlistNames?: string[]) => {
    setImporting(true);
    try {
      const res = await classicApi.applySoundsibleImport(workIds, playlistNames);
      toast.success(
        ct('library.importDone', {
          works: res.imported_works,
          recordings: res.imported_recordings,
          playlists: res.imported_playlists,
        }),
      );
      props.onImported?.();
    } catch {
      toast.error(ct('app.errorLoad'));
    } finally {
      setImporting(false);
    }
  };

  return (
    <div
      data-testid="soundsible-import-panel"
      style={{ display: 'flex', 'flex-direction': 'column', gap: 'var(--space-md)' }}
    >
      <Notice tone="info" title={ct('library.importTitle')}>
        {ct('library.importBody')}
      </Notice>

      <div style={{ display: 'flex', 'flex-wrap': 'wrap', gap: 'var(--space-sm)' }}>
        <Button variant="primary" size="sm" disabled={scanning()} onClick={() => void scan()}>
          {scanning() ? ct('library.importScanning') : ct('library.importScan')}
        </Button>
        <Show when={preview() && ((preview()!.works || []).length > 0 || (preview()!.playlists || []).length > 0)}>
          <Button
            variant="secondary"
            size="sm"
            disabled={importing()}
            onClick={() => void applyImport()}
          >
            {ct('library.importApplyAll')}
          </Button>
        </Show>
      </div>

      <Show when={preview()}>
        {(current) => (
          <>
            <Notice tone="neutral">
              {ct('library.importSummary', {
                tracks: current().tracks_scanned,
                matched: current().matched_tracks,
                works: current().works.length,
                playlists: current().playlists.length,
              })}
            </Notice>
            <Show
              when={current().works.length > 0 || current().playlists.length > 0}
              fallback={<Notice tone="neutral">{ct('library.importNone')}</Notice>}
            >
              <For each={current().works}>
                {(item) => (
                  <ListRow
                    title={item.work?.display_title || item.title}
                    subtitle={item.composer?.name || item.recording?.performers_summary}
                    artwork={false}
                    badge={<Tag tone="accent">{item.match_reasons.join(', ') || ct('work.badgeLocal')}</Tag>}
                    trailing={
                      <Button
                        size="sm"
                        variant="secondary"
                        disabled={importing()}
                        onClick={() => void applyImport([item.work_id], [])}
                      >
                        {ct('library.importApplyWork')}
                      </Button>
                    }
                  />
                )}
              </For>
              <For each={current().playlists}>
                {(pl) => (
                  <ListRow
                    title={pl.name}
                    subtitle={ct('library.worksCount', { count: pl.items.length })}
                    artwork={false}
                    trailing={
                      <Button
                        size="sm"
                        variant="secondary"
                        disabled={importing()}
                        onClick={() => void applyImport([], [pl.name])}
                      >
                        {ct('library.importApplyWork')}
                      </Button>
                    }
                  />
                )}
              </For>
            </Show>
          </>
        )}
      </Show>
    </div>
  );
}
