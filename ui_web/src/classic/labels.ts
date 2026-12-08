import { formatDuration } from '../lib/format';
import { ct } from './i18n';
import type { ClassicComposer, ClassicRecording, ClassicWork } from './types';

/**
 * How Classic names the things of its domain, in one place: periods, genres,
 * performer roles, how complete a recording is, whether its audio is found,
 * and the one-line descriptions of a composer, a work and a recording that
 * every row, card and header shows.
 */

const EPOCH_KEYS: Record<string, string> = {
  Medieval: 'medieval',
  Renaissance: 'renaissance',
  Baroque: 'baroque',
  Classical: 'classical',
  'Early Romantic': 'earlyRomantic',
  Romantic: 'romantic',
  'Late Romantic': 'lateRomantic',
  '20th Century': 'twentiethCentury',
  'Post-War': 'postWar',
  '21st Century': 'twentyFirstCentury',
};

export function epochLabel(epoch: string | null | undefined): string {
  if (!epoch) return '';
  const key = EPOCH_KEYS[epoch];
  return key ? ct(`epochs.${key}`) : epoch;
}

const GENRE_KEYS: Record<string, string> = {
  Orchestral: 'orchestral',
  Chamber: 'chamber',
  Keyboard: 'keyboard',
  Vocal: 'vocal',
  Stage: 'stage',
};

export function genreLabel(genre: string | null | undefined): string {
  if (!genre) return '';
  const key = GENRE_KEYS[genre];
  return key ? ct(`genres.${key}`) : genre;
}

export function roleLabel(role: string): string {
  switch (role) {
    case 'conductor': return ct('roles.conductor');
    case 'soloist': return ct('roles.soloist');
    case 'orchestra': return ct('roles.orchestra');
    case 'ensemble': return ct('roles.ensemble');
    case 'choir': return ct('roles.choir');
    default: return ct('roles.performer');
  }
}

export function completenessLabel(completeness: string | null | undefined): string {
  switch (completeness) {
    case 'complete': return ct('recording.complete');
    case 'partial': return ct('recording.partial');
    case 'excerpt': return ct('recording.excerpt');
    case 'local': return ct('recording.local');
    default: return '';
  }
}

/** Whether the audio of a recording has been found, as the listener needs to know it. */
export function audioStatusLabel(status: string | null | undefined): string {
  switch (status) {
    case 'playable':
    case 'resolved': return ct('recording.statusReady');
    case 'checking': return ct('recording.finding');
    case 'partial': return ct('recording.statusPartial');
    case 'unresolved':
    case 'needs_selection': return ct('recording.statusNeedsChoice');
    case 'unavailable': return ct('recording.statusUnavailable');
    default: return '';
  }
}

export function lifespan(composer: Pick<ClassicComposer, 'birth_year' | 'death_year'>): string {
  if (!composer.birth_year) return '';
  return composer.death_year ? `${composer.birth_year}–${composer.death_year}` : ct('composer.born', { year: composer.birth_year });
}

export function workTitle(work: Pick<ClassicWork, 'display_title' | 'title'>): string {
  return work.display_title || work.title;
}

export function movementCountLabel(count: number): string {
  return count > 1 ? ct('work.movementCount', { count }) : '';
}

const compact = (text: string) => text.toLowerCase().replace(/[^a-z♭♯#]/g, '');

/** The key, unless the title already says it ("B flat major" and "B-flat major" alike). */
export function keyBesideTitle(work: Pick<ClassicWork, 'key' | 'display_title' | 'title'>): string {
  return work.key && !compact(workTitle(work)).includes(compact(work.key)) ? work.key : '';
}

/** Facts of a work after its title: composer (unless the page is the composer's), genre, key, year, movements. */
export function workFacts(work: ClassicWork, opts: { composer?: boolean } = {}): string {
  return [
    opts.composer === false ? '' : work.composer?.name,
    genreLabel(work.genre),
    keyBesideTitle(work),
    work.year ? String(work.year) : '',
    movementCountLabel(work.movements?.length ?? 0),
  ].filter(Boolean).join(' · ');
}

/** The performers of a recording, conductor first, as one line. */
export function performersLine(recording: Pick<ClassicRecording, 'performers_summary' | 'performers'>): string {
  return recording.performers_summary || (recording.performers || []).map((p) => p.name).join(', ') || ct('recording.unknownPerformers');
}

/** The release facts of a recording: year, label, completeness when it is not complete. */
export function recordingFacts(recording: ClassicRecording): string {
  return [
    recording.year ? String(recording.year) : '',
    recording.label ?? '',
    recording.completeness !== 'complete' ? completenessLabel(recording.completeness) : '',
    recording.is_compilation ? ct('recording.compilation') : '',
  ].filter(Boolean).join(' · ');
}

export function durationLabel(seconds: number | null | undefined): string {
  return seconds ? formatDuration(seconds) : '';
}
