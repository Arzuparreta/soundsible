import { describe, expect, it } from 'vitest';
import {
  bodySections,
  resolveSections,
  topResultItem,
  withRowsOnScreen,
  type CatalogAnswer,
} from './searchSections';
import { matchesMusicSearchCategory } from './musicSearchPolicy.generated';
import type { CatalogItem, CatalogSection } from '../../types/music';

function item(id: string, type: string, title = id): CatalogItem {
  return { id, type, source: 'deezer', title } as CatalogItem;
}

describe('resolveSections', () => {
  it('follows the server order rather than a fixed one', () => {
    const items = [item('a1', 'album', 'In Rainbows'), item('t1', 'track', '15 Step')];
    const sections: CatalogSection[] = [
      { id: 'albums', layout: 'grid', item_ids: ['a1'], total: 1 },
      { id: 'songs', layout: 'rows', item_ids: ['t1'], total: 61 },
    ];

    expect(resolveSections(items, sections).map((s) => s.id)).toEqual(['albums', 'songs']);
  });

  it('keeps the pre-cap total so "see all N" needs no second request', () => {
    const sections: CatalogSection[] = [
      { id: 'songs', layout: 'rows', item_ids: ['t1'], total: 61 },
    ];

    expect(resolveSections([item('t1', 'track')], sections)[0].total).toBe(61);
  });

  it('drops ids the payload no longer carries instead of rendering holes', () => {
    const sections: CatalogSection[] = [
      { id: 'songs', layout: 'rows', item_ids: ['t1', 'gone'], total: 2 },
    ];

    expect(resolveSections([item('t1', 'track')], sections)[0].items.map((i) => i.id)).toEqual(['t1']);
  });

  it('omits a section whose every id is missing', () => {
    const sections: CatalogSection[] = [
      { id: 'songs', layout: 'rows', item_ids: ['t1'], total: 1 },
      { id: 'albums', layout: 'grid', item_ids: ['gone'], total: 1 },
    ];

    expect(resolveSections([item('t1', 'track')], sections).map((s) => s.id)).toEqual(['songs']);
  });

  it('falls back to the old grouping when a response carries no sections', () => {
    // An older server, or a cached body from before this contract existed. The
    // page still renders; it just loses the ordering intelligence.
    const items = [
      item('ar1', 'artist'),
      item('t1', 'track'),
      item('al1', 'album'),
    ];

    const resolved = resolveSections(items, []);

    expect(resolved.map((s) => s.id)).toEqual(['songs', 'artists', 'albums']);
    expect(resolved[0].layout).toBe('rows');
    expect(resolved[1].layout).toBe('grid_round');
  });

  it('infers a layout for a section that declares none', () => {
    const sections = [{ id: 'artists', item_ids: ['ar1'] }] as CatalogSection[];

    expect(resolveSections([item('ar1', 'artist')], sections)[0].layout).toBe('grid_round');
  });
});

describe('topResultItem', () => {
  it('returns the hero when the server named one', () => {
    const resolved = resolveSections(
      [item('ar1', 'artist', 'Radiohead'), item('t1', 'track')],
      [
        { id: 'top', layout: 'hero', item_ids: ['ar1'], total: 1 },
        { id: 'songs', layout: 'rows', item_ids: ['t1'], total: 1 },
      ],
    );

    expect(topResultItem(resolved)?.title).toBe('Radiohead');
    expect(bodySections(resolved).map((s) => s.id)).toEqual(['songs']);
  });

  it('returns nothing when the server was not confident enough', () => {
    const resolved = resolveSections(
      [item('t1', 'track')],
      [{ id: 'songs', layout: 'rows', item_ids: ['t1'], total: 1 }],
    );

    expect(topResultItem(resolved)).toBeNull();
  });
});

describe('music search categories', () => {
  it('slices the one response a tab is a view of', () => {
    const items = [item('t1', 'track'), item('l1', 'library_track'), item('ar1', 'artist'), item('al1', 'album')];
    const matches = (category: Parameters<typeof matchesMusicSearchCategory>[0]) =>
      items.filter(({ type }) => matchesMusicSearchCategory(category, type)).map(({ id }) => id);

    expect(matches('all')).toEqual(['t1', 'l1', 'ar1', 'al1']);
    expect(matches('track,library_track')).toEqual(['t1', 'l1']);
    expect(matches('artist')).toEqual(['ar1']);
    expect(matches('album')).toEqual(['al1']);
  });
});

describe('withRowsOnScreen', () => {
  const song = (id: string, title: string, artist: string, type = 'track') => ({ ...item(id, type, title), artist }) as CatalogItem;
  const answer = (query: string, complete: boolean, ...sections: Array<[string, CatalogItem[]]>): CatalogAnswer => ({
    query, complete, interpretedAs: '',
    items: [...new Map(sections.flatMap(([, items]) => items).map((one) => [one.id, one])).values()],
    sections: sections.map(([id, items]) => ({ id, item_ids: items.map((one) => one.id), total: items.length })),
  });
  const drawn = (one: CatalogAnswer) => resolveSections(one.items, one.sections).map((s) => [s.id, ...s.items.map((i) => i.id)]);
  const daft = item('ar1', 'artist', 'Daft Punk');
  const onceMore = song('d1', 'One More Time', 'Daft Punk');
  const aerodynamic = song('d2', 'Aerodynamic', 'Daft Punk');
  // As the server lays it out: the top result is in no other section.
  const shown = answer('daft pu', true,
    ['top', [daft]], ['songs', [onceMore, song('x', 'Daft Pulse', 'Somebody'), aerodynamic]],
    ['artists', [item('ar2', 'artist', 'Daft Punk Tribute')]]);

  it('keeps the rows that answer the longer query, in their places', () => {
    const quick = answer('daft punk', false, ['songs', [song('lib9', 'Veridis Quo', 'Daft Punk', 'library_track')]]);

    expect(drawn(withRowsOnScreen(quick, shown))).toEqual([
      ['top', 'ar1'], ['songs', 'lib9', 'd1', 'd2'], ['artists', 'ar2'],
    ]);
  });

  it('draws the row the quick answer has for a song already on screen, once', () => {
    const owned = song('lib1', 'One more time', 'Daft Punk', 'library_track');
    const merged = withRowsOnScreen(answer('daft punk', false, ['songs', [owned]]), shown);

    expect(drawn(merged)[1]).toEqual(['songs', 'lib1', 'd2']);
  });

  it.each([
    ['album', 'A Night at the Opera', 'Queen'],
    ['artist', 'Queen', undefined],
  ])('draws an owned %s once, whoever named it first', (type, title, artist) => {
    const provider = { ...item('deezer:1', type, title), artist } as CatalogItem;
    const owned = { ...item('library:1', type, title), artist } as CatalogItem;
    const section = `${type}s`;
    const merged = withRowsOnScreen(answer('queen', false, [section, [owned]]), answer('quee', true, [section, [provider]]));

    expect(drawn(merged)).toEqual([[section, 'library:1']]);
  });

  it('keeps the top result on screen, and the one it displaces with its kind', () => {
    const quick = answer('daft punk', false, ['top', [aerodynamic]], ['songs', [song('lib9', 'Veridis Quo', 'Daft Punk')]]);

    expect(drawn(withRowsOnScreen(quick, shown))).toEqual([
      ['top', 'ar1'], ['songs', 'lib9', 'd1', 'd2'], ['artists', 'ar2'],
    ]);
    const alone = answer('daft punk', false, ['top', [song('lib8', 'Digital Love', 'Daft Punk')]]);
    expect(drawn(withRowsOnScreen(alone, answer('daft pu', true, ['top', [daft]])))).toEqual([['top', 'ar1'], ['songs', 'lib8']]);
  });

  it('never draws the top result again below', () => {
    const led = answer('one more', true, ['top', [onceMore]], ['songs', [aerodynamic]]);
    expect(drawn(withRowsOnScreen(answer('one more t', false, ['songs', [onceMore]]), led))).toEqual([['top', 'd1']]);

    const unled = answer('one more', true, ['songs', [onceMore, song('d3', 'One More Night', 'Phil Collins')]]);
    expect(drawn(withRowsOnScreen(answer('one more ti', false, ['top', [onceMore]]), unled))).toEqual([['top', 'd1']]);
  });

  it('matches without accents, and drops everything about another query', () => {
    const rosalia = answer('rosalia', true, ['songs', [song('r', 'Malamente', 'Rosalía')]]);
    const quick = (query: string) => answer(query, false, ['songs', [song('q', 'Nuevo', query)]]);

    expect(drawn(withRowsOnScreen(quick('rosalia mal'), rosalia))).toEqual([['songs', 'q', 'r']]);
    expect(drawn(withRowsOnScreen(quick('balada'), rosalia))).toEqual([['songs', 'q']]);
  });

  it('is still a quick answer, for its own query', () => {
    const merged = withRowsOnScreen(answer('daft punk', false, ['songs', [aerodynamic]]), shown);

    expect([merged.query, merged.complete]).toEqual(['daft punk', false]);
  });
});
