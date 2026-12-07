import { createSignal } from 'solid-js';
import { request } from '../lib/http';
import { classicLocale } from './i18n';
import type {
  ClassicComposer,
  ClassicHistoryEntry,
  ClassicImportPreview,
  ClassicLibrarySnapshot,
  ClassicPerformerDetail,
  ClassicPlaylist,
  ClassicPreferences,
  ClassicRecording,
  ClassicResolution,
  ClassicTrace,
  ClassicWork,
  ComponentsPayload,
} from './types';

const [preferOriginalTitles, setPreferOriginalTitles] = createSignal(false);
const [developerTracesEnabled, setDeveloperTracesEnabled] = createSignal(false);

export { preferOriginalTitles, setPreferOriginalTitles, developerTracesEnabled, setDeveloperTracesEnabled };

function titleQuery(extra: Record<string, string | number | boolean | undefined> = {}): string {
  const params = new URLSearchParams();
  params.set('lang', classicLocale());
  if (preferOriginalTitles()) params.set('original', '1');
  for (const [k, v] of Object.entries(extra)) {
    if (v === undefined || v === '' || v === false) continue;
    params.set(k, v === true ? '1' : String(v));
  }
  const qs = params.toString();
  return qs ? `?${qs}` : '';
}

export interface ClassicHomePayload {
  epochs: string[];
  selected_epoch: string | null;
  composers: ClassicComposer[];
  recommended_works: ClassicWork[];
  recent_history: ClassicHistoryEntry[];
}

export interface ClassicSearchPayload {
  query: string;
  composers: ClassicComposer[];
  works: ClassicWork[];
  performers: { id: string; name: string; role: string; instrument?: string | null }[];
}

export interface ClassicInterpretationsPayload {
  work_id: string;
  queries: string[];
  recordings: ClassicRecording[];
  total_albums_examined: number;
  cached?: boolean;
}

export const classicApi = {
  components: () => request<ComponentsPayload>('/api/components'),
  installComponent: (id: string) => request<ComponentsPayload>(`/api/components/${encodeURIComponent(id)}/install`, { method: 'POST', timeoutMs: 20000 }),
  uninstallComponent: (id: string) => request<ComponentsPayload>(`/api/components/${encodeURIComponent(id)}/uninstall`, { method: 'POST', timeoutMs: 15000 }),
  deleteComponentData: (id: string) => request<ComponentsPayload>(`/api/components/${encodeURIComponent(id)}/data`, { method: 'DELETE', body: { confirm: true }, timeoutMs: 15000 }),

  home: (epoch?: string | null) =>
    request<ClassicHomePayload>(`/api/classic/home${titleQuery({ epoch: epoch || undefined })}`),

  search: (q: string, live = false) =>
    request<ClassicSearchPayload>(`/api/classic/search${titleQuery({ q, live })}`, {
      timeoutMs: live ? 20000 : 10000,
    }),

  composers: (opts: { epoch?: string; q?: string; popular?: boolean } = {}) =>
    request<{ epochs: string[]; composers: ClassicComposer[] }>(
      `/api/classic/composers${titleQuery({ epoch: opts.epoch, q: opts.q, popular: opts.popular })}`,
    ),

  composer: (id: string, enrich = false) =>
    request<ClassicComposer>(`/api/classic/composers/${encodeURIComponent(id)}${titleQuery({ enrich })}`, {
      timeoutMs: enrich ? 15000 : 10000,
    }),

  work: (id: string) =>
    request<ClassicWork>(`/api/classic/works/${encodeURIComponent(id)}${titleQuery()}`, {
      timeoutMs: 15000,
    }),

  interpretations: (workId: string, refresh = false) =>
    request<ClassicInterpretationsPayload>(
      `/api/classic/works/${encodeURIComponent(workId)}/interpretations${titleQuery({ refresh })}`,
      { timeoutMs: 30000 },
    ),

  recording: (recordingId: string, workId?: string) =>
    request<{
      recording: ClassicRecording;
      work: ClassicWork;
      resolution: ClassicResolution | null;
      traces: ClassicTrace[];
    }>(`/api/classic/recordings/${encodeURIComponent(recordingId)}${titleQuery({ work_id: workId })}`),

  resolveRecording: (recordingId: string, opts: { workId?: string; force?: boolean; releaseId?: string } = {}) =>
    request<ClassicResolution>(`/api/classic/recordings/${encodeURIComponent(recordingId)}/resolve`, {
      method: 'POST',
      body: {
        work_id: opts.workId,
        force: opts.force,
        release_id: opts.releaseId,
      },
      timeoutMs: 35000,
    }),

  resolveChoice: (
    recordingId: string,
    choice: string,
    payload: Record<string, unknown> = {},
  ) =>
    request<ClassicResolution>(`/api/classic/recordings/${encodeURIComponent(recordingId)}/resolve-choice`, {
      method: 'POST',
      body: { choice, ...payload },
      timeoutMs: 35000,
    }),

  performer: (performerId: string) =>
    request<ClassicPerformerDetail>(`/api/classic/performers/${encodeURIComponent(performerId)}${titleQuery()}`),

  library: () => request<ClassicLibrarySnapshot>('/api/classic/library'),

  saveLibraryItem: (kind: 'work' | 'recording' | 'composer' | 'performer', item: unknown) =>
    request<{ status: string; library: ClassicLibrarySnapshot }>('/api/classic/library/save', {
      method: 'POST',
      body: { kind, item },
    }),

  removeLibraryItem: (kind: 'work' | 'recording' | 'composer' | 'performer', id: string) =>
    request<{ status: string; library: ClassicLibrarySnapshot }>('/api/classic/library/save', {
      method: 'DELETE',
      body: { kind, id },
    }),

  createPlaylist: (name: string, description = '') =>
    request<ClassicPlaylist>('/api/classic/library/playlists', {
      method: 'POST',
      body: { name, description },
    }),

  deletePlaylist: (playlistId: string) =>
    request<{ status: string }>(`/api/classic/library/playlists/${encodeURIComponent(playlistId)}`, {
      method: 'DELETE',
    }),

  addPlaylistItem: (playlistId: string, item: { work_id: string; recording_id?: string | null; title?: string; work?: ClassicWork; recording?: ClassicRecording }) =>
    request<Record<string, unknown>>(`/api/classic/library/playlists/${encodeURIComponent(playlistId)}/items`, {
      method: 'POST',
      body: item,
    }),

  removePlaylistItem: (playlistId: string, itemId: string) =>
    request<{ status: string; playlists: ClassicPlaylist[] }>(`/api/classic/library/playlists/${encodeURIComponent(playlistId)}/items`, {
      method: 'DELETE',
      body: { item_id: itemId },
    }),

  recordHistory: (entry: { work_id: string; recording_id?: string | null; title?: string; composer_name?: string; performers_summary?: string; cover?: string | null }) =>
    request<{ status: string }>('/api/classic/library/history', {
      method: 'POST',
      body: entry,
    }),

  previewSoundsibleImport: () =>
    request<ClassicImportPreview>('/api/classic/import/soundsible', { timeoutMs: 20000 }),

  applySoundsibleImport: (workIds?: string[], playlistNames?: string[]) =>
    request<{
      status: string;
      imported_works: number;
      imported_recordings: number;
      imported_playlists: number;
    }>('/api/classic/import/soundsible', {
      method: 'POST',
      body: { work_ids: workIds, playlist_names: playlistNames },
      timeoutMs: 20000,
    }),

  preferences: () => request<ClassicPreferences>('/api/classic/preferences'),

  updatePreferences: (patch: Partial<ClassicPreferences>) =>
    request<ClassicPreferences>('/api/classic/preferences', {
      method: 'PUT',
      body: patch,
    }),

  traces: (opts: { workId?: string; recordingId?: string; limit?: number } = {}) =>
    request<{ traces: ClassicTrace[] }>(
      `/api/classic/traces${titleQuery({ work_id: opts.workId, recording_id: opts.recordingId, limit: opts.limit })}`,
    ),

  radio: (opts: { composerId?: string; epoch?: string } = {}) =>
    request<{ seed: { composer_id?: string | null; epoch?: string | null }; works: ClassicWork[] }>(
      `/api/classic/radio${titleQuery({ composer_id: opts.composerId, epoch: opts.epoch })}`,
    ),
};
