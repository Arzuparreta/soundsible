import { downloadForEpisode, downloadForKeys, isFavouriteKeys, isSavedKeys, ownedTrackForKeys } from '../../stores';
import { downloadFraction } from '../../lib/downloadProgress';
import type { Track } from '../../types/music';

/**
 * How a song is held, as one ladder: ＋ claims it, ⬇ gives it a file, the
 * ring shows the file arriving, ✓ states it is on disk. Each step implies the
 * ones before it, so a song is on exactly one.
 */
export type SongHolding = 'unsaved' | 'streaming' | 'downloading' | 'owned';

/**
 * Everything a control can show about one song, derived from its identity
 * keys alone. `CollectionButton`, `FavouriteButton`, the mobile row and the
 * song menus all read this object, so they cannot disagree about the same
 * song, and none of them repeats the precedence between owning, downloading
 * and saving.
 *
 * The fields are getters over the stores, not stored values: read inside a
 * tracking scope (JSX, a memo) they follow the stores; read once (a menu
 * being built) they are a snapshot. A field nobody reads costs nothing, which
 * matters for rows built while a list scrolls.
 */
export interface SongStatus {
  readonly holding: SongHolding;
  /** In the library at all: downloaded, or saved to stream. */
  readonly saved: boolean;
  readonly favourite: boolean;
  /** The library file, once there is one. */
  readonly owned: Track | null;
  /** The download in flight, from queued until the library lists its file. */
  readonly downloadProgress: number | null | undefined;
}

export function songStatus(keys: () => readonly string[]): SongStatus {
  const read = () => keys() as string[];
  return {
    get holding() {
      if (ownedTrackForKeys(read())) return 'owned';
      if (downloadForKeys(read())) return 'downloading';
      return isSavedKeys(read()) ? 'streaming' : 'unsaved';
    },
    get saved() { return isSavedKeys(read()); },
    get favourite() { return isFavouriteKeys(read()); },
    get owned() { return ownedTrackForKeys(read()); },
    get downloadProgress() {
      return ownedTrackForKeys(read()) ? undefined : downloadFraction(downloadForKeys(read()));
    },
  };
}

/** How a podcast episode is held: the same ladder from its second step, since
 * an episode is followed with its show rather than saved on its own. */
export type EpisodeStatus = Pick<SongStatus, 'holding' | 'downloadProgress'>;

export function episodeStatus(episode: () => { enclosureUrl?: string; downloaded: boolean }): EpisodeStatus {
  const download = () => downloadForEpisode(episode().enclosureUrl);
  return {
    get holding() {
      if (episode().downloaded) return 'owned';
      return download() ? 'downloading' : 'streaming';
    },
    get downloadProgress() {
      return episode().downloaded ? undefined : downloadFraction(download());
    },
  };
}
