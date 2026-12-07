import { artistKey } from '../../lib/artistRoute';
import { formatDuration } from '../../lib/format';

/**
 * What a song row's second line names: the artist, the album (on an artist's
 * page), or nothing the header already says (`'none'`, on an album's page,
 * where the touch layout fills the line with the song's length instead).
 */
export type RowCredit = 'artist' | 'album' | 'none';

/**
 * On an album's page the album's artist is already in the header: a song names
 * an artist only when its credit is someone else's (a guest, a compilation).
 */
export function albumRowCredit(songArtist: string | undefined, albumArtist: string | undefined): RowCredit {
  const own = artistKey(albumArtist ?? '');
  return own && artistKey(songArtist ?? '') === own ? 'none' : 'artist';
}

/** The touch layout's second line for a credit. */
export function rowSubtitle(credit: RowCredit, song: { artist?: string | null; album?: string | null; duration?: number | null }): string | undefined {
  if (credit === 'artist') return song.artist ?? undefined;
  if (credit === 'album') return song.album ?? undefined;
  return formatDuration(song.duration);
}
