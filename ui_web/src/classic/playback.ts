import type { ContextTrack, PlaybackContextDescriptor } from '../lib/playbackQueue';
import { actions } from '../stores';
import { classicApi } from './api';
import type { ClassicRecording, ClassicResolution, ClassicWork } from './types';

export function formatTime(seconds?: number | null): string {
  if (seconds == null || !Number.isFinite(seconds) || seconds < 0) return '0:00';
  const total = Math.floor(seconds);
  const mins = Math.floor(total / 60);
  const secs = total % 60;
  return `${mins}:${secs.toString().padStart(2, '0')}`;
}

function normalizeCatalogueToken(text: string): string {
  return text
    .toLowerCase()
    .normalize('NFKD')
    .replace(/[\u0300-\u036f]/g, '')
    .replace(/[.,;:/\-–—()'"’]+/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
}

function workTitleContainsCatalogue(workTitle: string, catalogueNumber: string): boolean {
  const normTitle = normalizeCatalogueToken(workTitle);
  const normCat = normalizeCatalogueToken(catalogueNumber);
  if (!normTitle || !normCat) return false;
  const escapedNorm = normCat.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  if (new RegExp(`(?:^|\\s)${escapedNorm}(?:\\s|$)`).test(normTitle)) return true;
  const compactCat = normCat.replace(/\s+/g, '');
  const compactSource = workTitle
    .toLowerCase()
    .normalize('NFKD')
    .replace(/[\u0300-\u036f]/g, '')
    .replace(/[.,;:/\-–—()'"’\s]+/g, '');
  const escapedCompact = compactCat.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  return new RegExp(`(?:^|[^a-z0-9])${escapedCompact}(?:[^0-9]|$)`).test(compactSource);
}

export function formatClassicWorkLine(
  composer?: string | null,
  workTitle?: string | null,
  catalogueNumber?: string | null,
): string {
  const cleanComposer = composer?.trim() || '';
  const cleanWork = workTitle?.trim() || '';
  const cleanCat = catalogueNumber?.trim() || '';
  const includeCat = Boolean(cleanCat && (!cleanWork || !workTitleContainsCatalogue(cleanWork, cleanCat)));
  return [cleanComposer, cleanWork, includeCat ? cleanCat : ''].filter(Boolean).join(' · ');
}

const LEADING_MOVEMENT_PREFIX =
  /^(?:\d+\s*[.\-–—:)]|(?:X{0,3}(?:IX|IV|V?I{1,3})|V)\s*[.\-–—:)]|(?:II|III|IV|VI|VII|VIII|IX|XI|XII)(?:\s|$))/i;

const SPLIT_MOVEMENT_PREFIX =
  /^(?:(X{1,3}(?:IX|IV|VI{0,3}|I{0,3})|IX|IV|VI{0,3}|I{1,3})|(\d+))\s*[.\-–—:)]\s+(.+)$/i;

export function splitMovementLabel(title: string, position: number): { index: string; title: string } {
  const clean = title.trim();
  if (!clean) return { index: String(position), title: String(position) };
  const match = SPLIT_MOVEMENT_PREFIX.exec(clean);
  if (match) {
    const index = (match[1] ?? match[2] ?? String(position)).trim();
    const rest = match[3].trim();
    if (rest) return { index, title: rest };
  }
  return { index: String(position), title: clean };
}

export function formatMovementTitle(title: string, position: number, total: number): string {
  const clean = title.trim();
  if (!clean) return total > 1 ? String(position) : '';
  if (total <= 1 || LEADING_MOVEMENT_PREFIX.test(clean)) return clean;
  return `${position}. ${clean}`;
}

export function unitIdForRecording(recordingId: string, overrideSuffix?: string): string {
  return overrideSuffix ? `classic-rec:${recordingId}:${overrideSuffix}` : `classic-rec:${recordingId}`;
}

export function buildClassicUnitTracks(
  work: ClassicWork,
  recording: ClassicRecording,
  resolution: ClassicResolution,
  unitSuffix?: string,
): ContextTrack[] {
  const playable = (resolution.movements || []).filter(m => Boolean(m.video_id || m.track_id));
  const total = playable.length;
  const unitId = unitIdForRecording(recording.id, unitSuffix);
  const composerName = work.composer?.short_name || work.composer?.name || 'Classical';
  const workTitle = work.display_title || work.title;
  const sourceKind = resolution.source_kind || 'ytmusic_album';
  const sourceWarning = resolution.source_warning;

  return playable.map((mvt, index) => {
    const isLocal = Boolean(mvt.track_id) && mvt.source === 'local';
    const trackId = isLocal ? String(mvt.track_id) : String(mvt.video_id);
    return {
      id: trackId,
      title: mvt.title || `${workTitle} — ${mvt.position}`,
      artist: recording.performers_summary || composerName,
      album: workTitle,
      duration: Number(mvt.duration || 0),
      source: isLocal ? undefined : 'preview',
      youtube_id: mvt.video_id ?? undefined,
      cover: recording.cover ?? undefined,
      unitId,
      unitIndex: index,
      unitTotal: total,
      unitLabel: `${composerName} — ${workTitle}`,
      attaccaNext: Boolean(mvt.attacca_next),
      composer: work.composer?.name || composerName,
      workTitle,
      workId: work.id,
      recordingId: recording.id,
      movementLabel: formatMovementTitle(mvt.title || workTitle, mvt.position, total),
      catalogueNumber: work.catalogue_number ?? undefined,
      performersSummary: recording.performers_summary,
      sourceKind: mvt.source_kind ?? sourceKind,
      sourceWarning,
      verified: mvt.verified ?? false,
    };
  });
}

export function isPlayableResolution(resolution: ClassicResolution | null | undefined): boolean {
  if (!resolution) return false;
  if (resolution.status !== 'resolved' && resolution.status !== 'playable') return false;
  return (resolution.movements || []).some(m => Boolean(m.video_id || m.track_id));
}

export function playClassicRecording(
  work: ClassicWork,
  recording: ClassicRecording,
  resolution: ClassicResolution,
  startIndex = 0,
): ContextTrack[] {
  const tracks = buildClassicUnitTracks(work, recording, resolution);
  if (tracks.length === 0) return [];
  const composerName = work.composer?.short_name || work.composer?.name || '';
  const workTitle = work.display_title || work.title;
  const ctx: PlaybackContextDescriptor = {
    id: `work:${work.id}:${recording.id}`,
    kind: 'work',
    label: composerName ? `${composerName} — ${workTitle}` : workTitle,
    cover: recording.cover ?? undefined,
    destination: `/work/${encodeURIComponent(work.id)}`,
  };
  actions.playFrom(tracks, Math.max(0, Math.min(startIndex, tracks.length - 1)), {
    context: ctx,
    preserveManual: false,
  });
  void classicApi.recordHistory({
    work_id: work.id,
    recording_id: recording.id,
    title: workTitle,
    composer_name: work.composer?.name || composerName,
    performers_summary: recording.performers_summary,
    cover: recording.cover ?? null,
  }).catch(() => {});
  return tracks;
}

export function enqueueClassicRecording(
  work: ClassicWork,
  recording: ClassicRecording,
  resolution: ClassicResolution,
): ContextTrack[] {
  const tracks = buildClassicUnitTracks(work, recording, resolution, Date.now().toString(36));
  if (tracks.length === 0) return [];
  actions.enqueueUnit(tracks);
  return tracks;
}

export function playClassicRecordingNext(
  work: ClassicWork,
  recording: ClassicRecording,
  resolution: ClassicResolution,
): ContextTrack[] {
  const tracks = buildClassicUnitTracks(work, recording, resolution, Date.now().toString(36));
  if (tracks.length === 0) return [];
  actions.playUnitNext(tracks);
  return tracks;
}

export async function startClassicRadio(opts: { composerId?: string; epoch?: string; label: string }): Promise<boolean> {
  const program = await classicApi.radio({ composerId: opts.composerId, epoch: opts.epoch });
  const queueTracks: ContextTrack[] = [];
  for (const work of (program.works || []).slice(0, 5)) {
    try {
      const interps = await classicApi.interpretations(work.id);
      const candidates = (interps.recordings || []).filter(r => !r.is_excerpt);
      for (const rec of candidates.slice(0, 2)) {
        const res = await classicApi.resolveRecording(rec.id, { workId: work.id });
        if (isPlayableResolution(res)) {
          queueTracks.push(...buildClassicUnitTracks(work, rec, res, `radio-${work.id}`));
          break;
        }
      }
    } catch {
      /* skip work that failed to resolve in radio program */
    }
    if (queueTracks.length >= 16) break;
  }
  if (queueTracks.length === 0) return false;
  actions.playFrom(queueTracks, 0, {
    context: {
      id: `classic-radio:${opts.composerId || opts.epoch || 'all'}`,
      kind: 'classic_radio',
      label: opts.label,
    },
    preserveManual: false,
  });
  return true;
}
