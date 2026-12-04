import { mediaOrigin } from './config';
import { artworkMetadataFor } from './media';
import { podcastArtworkCandidates } from './podcastArtwork';

const candidatesCache = new Map<string, string>();
const MAX_CANDIDATES = 2048;
const ROW_WIDTHS = [160, 320];
const ARTWORK_WIDTHS = [...ROW_WIDTHS, 640, 960, 1280];

export function artworkCandidates(src: string, thumbnail = false): string | undefined {
  const base = `${mediaOrigin()}/api/static/cover/`;
  if (!src.startsWith(base)) return thumbnail ? undefined : podcastArtworkCandidates(src);
  const [identity, query = ''] = src.slice(base.length).split('?');
  const meta = artworkMetadataFor(decodeURIComponent(identity));
  const cap = meta?.artwork_width && meta?.artwork_height
    ? Math.min(meta.artwork_width, meta.artwork_height) : 1280;
  const key = `${src}|${meta?.artwork_revision}|${cap}|${thumbnail}`;
  const cached = candidatesCache.get(key);
  if (cached !== undefined) return cached;

  const params = new URLSearchParams(query);
  if (thumbnail) {
    if (params.get('size') !== 'thumb') return undefined;
    params.delete('size');
  }
  const seen = new Set<number>();
  const sizes = thumbnail ? ROW_WIDTHS : ARTWORK_WIDTHS;
  const result = sizes.flatMap(size => {
    const actual = Math.min(size, cap);
    if (seen.has(actual)) return [];
    seen.add(actual);
    params.set('size', String(size));
    params.set('fit', 'square');
    if (meta?.artwork_revision) params.set('rev', meta.artwork_revision);
    return [`${base}${identity}?${params} ${actual}w`];
  }).join(', ');
  if (candidatesCache.size >= MAX_CANDIDATES) candidatesCache.delete(candidatesCache.keys().next().value!);
  candidatesCache.set(key, result);
  return result;
}
