/**
 * Turns a catalog search response into the page layout, in the server's order.
 *
 * The Search route used to re-group a rank-ordered list into a fixed
 * songs -> artists -> albums order with no cap on the songs, so searching an
 * artist showed thirty of their tracks before the artist themselves. The Now
 * Playing panel did the same thing in the opposite order. Neither could tell
 * you which result actually answered the query.
 *
 * The server now decides both — which row leads and what order the sections go
 * in — and every surface reads that decision from here. What is deliberately
 * *not* shared is the rendering: the route draws grids of cards, the panel draws
 * a list of rows. Share the order, not the pixels.
 */

import type { CatalogItem, CatalogSection } from '../../types/music';
import { foldSearchText } from '../../lib/librarySearch';

export type SectionLayout = 'hero' | 'rows' | 'grid' | 'grid_round';

/**
 * One `searchCache` namespace for every catalog search, shared by the Search
 * route and the Now Playing panel.
 *
 * It used to be one namespace per tab, and the panel cached nothing at all — so
 * the same query could be fetched four times over.
 */
export const CATALOG_CACHE_NS = 'catalog:all';

export interface CachedCatalog {
  items: CatalogItem[];
  sections: CatalogSection[];
  interpretedAs: string;
}

/** The answer on screen, which can be the previous query's or a quick one. */
export interface CatalogAnswer extends CachedCatalog {
  /** The query it answers, as `searchKey` gives it; empty when nothing is shown. */
  query: string;
  /** False for a quick answer: the providers have not been heard yet. */
  complete: boolean;
}

export const NO_ANSWER: CatalogAnswer = { query: '', complete: false, items: [], sections: [], interpretedAs: '' };

const WORD = /[\p{L}\p{N}]+/gu;
const words = (text: string): string[] => foldSearchText(text).match(WORD) ?? [];

/** Whether every word of the query starts a word of the item's names. */
function names(item: CatalogItem, query: string[]): boolean {
  const own = words([item.title, item.artist, item.album].filter(Boolean).join(' '));
  return query.every((word) => own.some((candidate) => candidate.startsWith(word)));
}

/**
 * A result by what it is called: the library's row and a provider's differ in
 * id, for a song as for an album or an artist.
 */
function resultName(item: CatalogItem): string | null {
  const title = words(item.title).join(' ');
  if (!title) return null;
  if (item.type === 'artist') return `artist|${title}`;
  const kind = item.type === 'library_track' ? 'track' : item.type;
  if (kind !== 'track' && kind !== 'album') return null;
  return `${kind}|${words(item.artist ?? '').join(' ')}|${title}`;
}

/**
 * A quick answer, completed with what is already on screen and answers it too.
 *
 * Typing mostly adds letters to the same words, so most rows of the last answer
 * are rows of the next one. The quick answer often knows only the library, and
 * alone it would take the providers' rows away for the half second it takes them
 * to say the same again. The rows that stay keep their places; the new ones go
 * first in their section.
 *
 * As in the server's own layout, the top result is in no other section.
 */
export function withRowsOnScreen(quick: CatalogAnswer, shown: CatalogAnswer): CatalogAnswer {
  const query = words(quick.query);
  if (!query.length || !shown.sections.length || !quick.sections.length) return quick;
  const items = new Map(quick.items.map((item) => [item.id, item] as const));
  const byName = new Map<string, CatalogItem>();
  for (const item of quick.items) {
    const name = resultName(item);
    if (name && !byName.has(name)) byName.set(name, item);
  }
  const before = new Map(shown.items.map((item) => [item.id, item] as const));
  /** The row to draw where `id` was drawn, if the new query still has one. */
  const stays = (id: string): string | null => {
    const item = before.get(id);
    if (!item) return null;
    const known = items.get(id) ?? byName.get(resultName(item) ?? '');
    if (known) return known.id;
    if (!names(item, query)) return null;
    items.set(id, item);
    return id;
  };

  const topOf = (answer: CatalogAnswer) => answer.sections.find((section) => section.id === 'top');
  const quickTop = topOf(quick)?.item_ids?.[0] ?? null;
  const shownTop = topOf(shown)?.item_ids?.[0];
  const top = (shownTop ? stays(shownTop) : null) ?? quickTop;
  // The quick answer's own top result gives way to the one on screen, and then
  // belongs with its kind.
  const displaced = quickTop !== null && quickTop !== top ? items.get(quickTop) : undefined;
  const home = displaced && FALLBACK_SPECS.find((spec) => spec.types.includes(displaced.type));

  const answered = new Map(quick.sections.map((section) => [section.id, section] as const));
  const sections: CatalogSection[] = [];
  const place = (section: CatalogSection, before: string[]) => {
    const own = answered.get(section.id);
    answered.delete(section.id);
    const kept = new Set(before.map(stays).filter((id): id is string => id !== null));
    const first = displaced && home?.id === section.id ? [displaced.id] : [];
    const fresh = [...first, ...(own?.item_ids ?? [])].filter((id) => !kept.has(id));
    const ids = [...new Set([...fresh, ...kept])].filter((id) => id !== top);
    if (ids.length) sections.push({ ...section, ...own, item_ids: ids, total: Math.max(ids.length, own?.total ?? 0) });
  };
  answered.delete('top');
  if (top) sections.push({ id: 'top', layout: 'hero', item_ids: [top], total: 1 });
  for (const section of shown.sections) if (section.id !== 'top') place(section, section.item_ids ?? []);
  for (const section of [...answered.values()]) place(section, []);
  if (displaced && home && !sections.some((section) => section.id === home.id)) {
    sections.push({ id: home.id, layout: home.layout, item_ids: [displaced.id], total: 1 });
  }
  return { ...quick, items: [...items.values()], sections };
}

export interface ResolvedSection {
  id: string;
  layout: SectionLayout;
  items: CatalogItem[];
  /** Pre-cap count, so "see all 61" needs no second request. */
  total: number;
}

/** The order the server falls back to, and the one older responses implied. */
const FALLBACK_SPECS: Array<{ id: string; layout: SectionLayout; types: string[] }> = [
  { id: 'songs', layout: 'rows', types: ['track', 'library_track'] },
  { id: 'artists', layout: 'grid_round', types: ['artist'] },
  { id: 'albums', layout: 'grid', types: ['album'] },
  { id: 'playlists', layout: 'grid', types: ['playlist'] },
];

const LAYOUTS: SectionLayout[] = ['hero', 'rows', 'grid', 'grid_round'];

function layoutOf(section: CatalogSection): SectionLayout {
  const declared = section.layout as SectionLayout | undefined;
  if (declared && LAYOUTS.includes(declared)) return declared;
  return FALLBACK_SPECS.find((spec) => spec.id === section.id)?.layout ?? 'rows';
}

/**
 * Resolve section id lists against the items array.
 *
 * Falls back to the old hardcoded grouping when a response carries no sections
 * — an older server, or a cached body from before this contract existed. The
 * page still renders; it just loses the ordering intelligence.
 */
export function resolveSections(
  items: CatalogItem[],
  sections?: CatalogSection[] | null,
): ResolvedSection[] {
  if (!sections?.length) return fallbackSections(items);
  const byId = new Map(items.map((item) => [item.id, item] as const));
  const resolved: ResolvedSection[] = [];
  for (const section of sections) {
    // An id the payload no longer carries is dropped rather than rendered as a
    // hole: sections and items can disagree across a cache boundary.
    const members = (section.item_ids ?? [])
      .map((id) => byId.get(id))
      .filter((item): item is CatalogItem => !!item);
    if (members.length) {
      resolved.push({
        id: section.id,
        layout: layoutOf(section),
        items: members,
        total: section.total ?? members.length,
      });
    }
  }
  return resolved.length ? resolved : fallbackSections(items);
}

function fallbackSections(items: CatalogItem[]): ResolvedSection[] {
  return FALLBACK_SPECS.map((spec) => {
    const members = items.filter((item) => spec.types.includes(item.type));
    return { id: spec.id, layout: spec.layout, items: members, total: members.length };
  }).filter((section) => section.items.length > 0);
}

/** The row the server is confident enough to lead with, if any. */
export function topResultItem(
  sections: ResolvedSection[],
): CatalogItem | null {
  return sections.find((section) => section.id === 'top')?.items[0] ?? null;
}

/** Sections minus the hero, which its own surface renders separately. */
export function bodySections(sections: ResolvedSection[]): ResolvedSection[] {
  return sections.filter((section) => section.id !== 'top');
}
