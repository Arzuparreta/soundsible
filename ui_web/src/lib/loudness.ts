/**
 * Turning a measurement into a gain.
 *
 * Pure, and deliberately so: this is the one place that decides how loud
 * anything plays, and it must be provable in isolation rather than inferred
 * from the mixer's behaviour.
 *
 * The rule is ReplayGain 2.0's: correct towards a fixed target, then refuse
 * any part of that correction that would push the file's own true peak past a
 * ceiling. That second step is what makes clipping impossible *without* a
 * limiter — no compression, no pumping, nothing added to the signal that was
 * not in the recording. Every result is one constant gain per track, chosen
 * before it starts; nothing here ever moves the volume inside a song.
 */

import type { Track } from '../types/music';
import {
  ALBUM_COVERAGE,
  MAX_GAIN_DB,
  MAX_LINEAR,
  MIN_GAIN_DB,
  MIN_LINEAR,
  PEAK_CEILING_DBTP,
  TARGET_LUFS,
  UNMEASURABLE_LUFS,
  UNMEASURED_ASSUMED_LUFS,
  UNMEASURED_GAIN_DB,
  albumReference as generatedAlbumReference,
  gainToLinear,
  isMeasured,
  levelFor as generatedLevelFor,
  levelGainDb,
} from './loudnessPolicy.generated';

export {
  ALBUM_COVERAGE,
  MAX_GAIN_DB,
  MAX_LINEAR,
  MIN_GAIN_DB,
  MIN_LINEAR,
  PEAK_CEILING_DBTP,
  TARGET_LUFS,
  UNMEASURABLE_LUFS,
  UNMEASURED_ASSUMED_LUFS,
  UNMEASURED_GAIN_DB,
  gainToLinear,
  isMeasured,
  levelGainDb,
};

export interface LoudnessFacts {
  loudness_lufs?: number | null;
  loudness_peak_dbtp?: number | null;
}

export function albumReference(tracks: readonly (Track & LoudnessFacts)[]): { lufs: number; peak: number } | null {
  return generatedAlbumReference(tracks);
}

export interface LevelContext {
  enabled: boolean;
  shuffle: boolean;
  /** The other queue entries, used to find the rest of an album. */
  siblings?: readonly (Track & LoudnessFacts)[];
  /** Identifies which album this entry was played as part of, if any. */
  contextKind?: string | null;
  contextId?: string | null;
  /** Atomic playback-unit identity (C3): applies one constant gain across the
   * recording's movements regardless of shuffle or queue context. */
  unitId?: string | null;
  unitSiblings?: readonly (Track & LoudnessFacts)[];
}

export function levelFor(track: (Track & LoudnessFacts) | null | undefined, ctx: LevelContext): number {
  return generatedLevelFor(track, ctx);
}
