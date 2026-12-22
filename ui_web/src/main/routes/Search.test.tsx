import { PageIndicator } from '../../shell/AppBar';
import type { Track } from '../../types/music';
import { fireEvent, render, screen, waitFor, within } from '@solidjs/testing-library';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import Search from './Search';
import { setLocale } from '../../lib/i18n';
import { resetDiscoveryFeed } from '../../lib/discoveryFeedStore';
import { clearSearchCache } from '../lib/searchCache';
import { COMPLETE_DELAY_MS, QUICK_DELAY_MS, resetSearchPace } from '../lib/searchPace';
import { RELEASE_GRACE_MS } from '../lib/searchPress';
import { setSearchHistoryEnabled } from '../../lib/searchHistory';
import { encodeTrackCapsule } from '../../lib/trackShare';
import { openSearch } from '../../lib/searchFocus';

const apiMock = vi.hoisted(() => ({
  getDiscoveryMusicFeed: vi.fn(),
  searchCatalog: vi.fn(),
  searchYouTube: vi.fn(),
  suggest: vi.fn(),
  peekYouTube: vi.fn(),
  enqueueDownload: vi.fn(),
  emitDiscoveryEvent: vi.fn(),
  resolveCatalogItem: vi.fn(),
  saveCatalogItem: vi.fn(),
  prefetchPreviews: vi.fn(() => Promise.resolve({ status: 'queued' })),
}));
const storeMock = vi.hoisted(() => ({
  playTrack: vi.fn(),
  library: [] as Array<Record<string, unknown>>,
  djActive: false,
}));
const shellMock = vi.hoisted(() => ({ desktop: false }));
const routerMock = vi.hoisted(() => ({
  params: {} as Record<string, string>,
  setParams: vi.fn(),
}));

vi.mock('@solidjs/router', () => ({
  useNavigate: () => vi.fn(),
  useSearchParams: () => [routerMock.params, routerMock.setParams],
}));
vi.mock('../../lib/api', () => ({ api: apiMock }));
vi.mock('../../lib/contract', () => ({ servesContract: () => false }));
vi.mock('../../lib/shellLayout', async (importOriginal) => ({
  ...await importOriginal<typeof import('../../lib/shellLayout')>(),
  desktopShell: () => shellMock.desktop,
}));
vi.mock('../../lib/musicNavigation', async (importOriginal) => ({
  ...await importOriginal<typeof import('../../lib/musicNavigation')>(),
  navigateMusic: vi.fn(),
}));
vi.mock('../../lib/media', async (importOriginal) => ({
  ...await importOriginal<typeof import('../../lib/media')>(),
  coverUrl: (id: string) => `/cover/${id}`,
}));
vi.mock('../../lib/toast', () => ({
  toast: {
    info: vi.fn(),
    success: vi.fn(),
    error: vi.fn(),
    loading: vi.fn(() => ({ update: vi.fn() })),
  },
}));
vi.mock('../../stores', async () => {
  const { identityMock } = await import('../../lib/identityMock');
  return {
    musicLibrary: () => storeMock.library,
    setNowPlayingOpen: vi.fn(),
    actions: {
      playTrack: storeMock.playTrack,
      loadDownloads: vi.fn(),
      linkCatalogItem: vi.fn(),
    },
    state: {
      get library() {
        return storeMock.library;
      },
      playback: { currentTrack: null, queue: [] },
      autoMode: { get active() { return storeMock.djActive; } },
      downloads: { queue: [] },
    },
    ...identityMock({ currentTrack: () => null, library: () => storeMock.library as unknown as Track[] }),
  };
});

/** Long enough for a typed query to have been asked for in full. */
const SETTLED = COMPLETE_DELAY_MS + 10;
/** Queries asked for in full; each one also has a quick request. */
const completeQueries = () => apiMock.searchCatalog.mock.calls.filter(([, , stage]) => !stage).map(([query]) => query);
const never = () => new Promise(() => {});

const filterButtons = () => within(screen.getByRole('group', { name: 'Filter results' })).getAllByRole('button');

describe('Search route', () => {
  beforeEach(() => {
    setLocale('en');
    // Module scope outlives a test the way it outlives a navigation.
    resetDiscoveryFeed();
    clearSearchCache();
    resetSearchPace();
    vi.useFakeTimers();
    apiMock.getDiscoveryMusicFeed.mockResolvedValue({ items: [], browse_sections: [] });
    storeMock.library = [];
    storeMock.djActive = false;
    shellMock.desktop = false;
    routerMock.params = {};
    window.location.hash = '#/search';
    apiMock.searchCatalog.mockResolvedValue({ items: [], sections: [] });
    apiMock.searchYouTube.mockResolvedValue([
      { id: 'abc12345678', title: 'Oliver Heldens Live Set', channel: 'Oliver Heldens', duration: 3600 },
    ]);
    apiMock.suggest.mockResolvedValue([]);
    apiMock.peekYouTube.mockResolvedValue({
      id: 'dQw4w9WgXcQ',
      title: 'Direct Video',
      channel: 'Uploader',
    });
    apiMock.enqueueDownload.mockResolvedValue({ status: 'queued' });
    apiMock.emitDiscoveryEvent.mockResolvedValue({ status: 'ok' });
    apiMock.resolveCatalogItem.mockResolvedValue({});
    apiMock.saveCatalogItem.mockResolvedValue({ status: 'queued' });
  });

  afterEach(() => {
    setLocale('en');
    vi.useRealTimers();
    vi.clearAllMocks();
  });

  it.each(['resolve', 'reject'])('keeps the Artists filter through an Extremoduro search: %s', async (outcome) => {
    let resolve!: (value: unknown) => void;
    let reject!: (error: Error) => void;
    apiMock.searchCatalog.mockImplementation((_query, _signal, stage) => stage ? never() : new Promise((yes, no) => { resolve = yes; reject = no; }));
    render(() => <Search />);
    fireEvent.input(screen.getByPlaceholderText('What do you want to play?'), { target: { value: 'Extremoduro' } });
    fireEvent.click(screen.getByRole('button', { name: 'Artists' }));
    await vi.advanceTimersByTimeAsync(SETTLED);
    expect(apiMock.searchCatalog).toHaveBeenCalledWith('Extremoduro', expect.any(AbortSignal));
    expect(apiMock.peekYouTube).not.toHaveBeenCalled();
    if (outcome === 'resolve') resolve({ items: [], sections: [] });
    else reject(new Error('offline'));
    await vi.advanceTimersByTimeAsync(0);
    expect(screen.getByRole('button', { name: 'Artists' })).toHaveAttribute('aria-pressed', 'true');
    expect(filterButtons()).toHaveLength(4);
    expect(completeQueries()).toHaveLength(1);
  });

  it('ignores an old response during debounce and after the next response or clearing', async () => {
    const pending: Array<(value: unknown) => void> = [];
    apiMock.searchCatalog.mockImplementation((_query, _signal, stage) => stage ? never() : new Promise((resolve) => pending.push(resolve)));
    render(() => <Search />);
    const input = screen.getByPlaceholderText('What do you want to play?');
    const response = (title: string) => ({ items: [{ id: title, type: 'artist', source: 'deezer', title, artist: title }], sections: [] });
    fireEvent.input(input, { target: { value: 'previous' } });
    await vi.advanceTimersByTimeAsync(SETTLED);
    fireEvent.input(input, { target: { value: 'Extremoduro' } });
    pending[0](response('Stale artist'));
    await vi.advanceTimersByTimeAsync(0);
    expect(screen.queryByText('Stale artist')).not.toBeInTheDocument();
    await vi.advanceTimersByTimeAsync(SETTLED);
    pending[1](response('Extremoduro'));
    await vi.advanceTimersByTimeAsync(0);
    expect(screen.getAllByText('Extremoduro').length).toBeGreaterThan(0);
    fireEvent.input(input, { target: { value: 'another query' } });
    await vi.advanceTimersByTimeAsync(SETTLED);
    fireEvent.input(input, { target: { value: '' } });
    pending[2](response('Cleared artist'));
    await vi.advanceTimersByTimeAsync(SETTLED);
    expect(screen.queryByText('Cleared artist')).not.toBeInTheDocument();
  });

  it('keeps the newest result when requests finish in reverse order', async () => {
    const pending: Array<(value: unknown) => void> = [];
    apiMock.searchCatalog.mockImplementation((_query, _signal, stage) => stage ? never() : new Promise((resolve) => pending.push(resolve)));
    render(() => <Search />);
    const input = screen.getByPlaceholderText('What do you want to play?');
    for (const value of ['previous', 'Extremoduro']) {
      fireEvent.input(input, { target: { value } });
      await vi.advanceTimersByTimeAsync(SETTLED);
    }
    pending[1]({ items: [{ id: 'new', type: 'artist', source: 'deezer', title: 'Current artist' }], sections: [] });
    await vi.advanceTimersByTimeAsync(0);
    pending[0]({ items: [{ id: 'old', type: 'artist', source: 'deezer', title: 'Old artist' }], sections: [] });
    await vi.advanceTimersByTimeAsync(0);
    expect(screen.getAllByText('Current artist').length).toBeGreaterThan(0);
    expect(screen.queryByText('Old artist')).not.toBeInTheDocument();
  });

  it('preserves explicit YouTube IDs and drops stale suggestions when returning to intelligent search', async () => {
    let resolve!: (value: string[]) => void;
    apiMock.suggest.mockImplementation(() => new Promise((yes) => { resolve = yes; }));
    render(() => <Search />);
    const input = screen.getByPlaceholderText('What do you want to play?');
    fireEvent.input(input, { target: { value: 'yt: old query' } });
    await vi.advanceTimersByTimeAsync(130);
    fireEvent.input(input, { target: { value: 'Extremoduro' } });
    resolve(['Stale suggestion']);
    await vi.advanceTimersByTimeAsync(SETTLED);
    expect(screen.queryByText('Stale suggestion')).not.toBeInTheDocument();
    expect(apiMock.searchCatalog).toHaveBeenCalledWith('Extremoduro', expect.any(AbortSignal));
    fireEvent.input(input, { target: { value: 'yt: dQw4w9WgXcQ' } });
    fireEvent.keyDown(input, { key: 'Enter' });
    await vi.advanceTimersByTimeAsync(SETTLED);
    expect(apiMock.peekYouTube).toHaveBeenCalledWith('https://www.youtube.com/watch?v=dQw4w9WgXcQ', expect.any(AbortSignal));
  });

  it('returns to intelligent search after replacing a link and keeps longer typed queries there', async () => {
    render(() => <Search />);
    const input = screen.getByPlaceholderText('What do you want to play?');
    fireEvent.input(input, { target: { value: 'https://youtu.be/dQw4w9WgXcQ' } });
    await vi.advanceTimersByTimeAsync(SETTLED);
    for (const value of ['Extremoduro', 'Extremoduro canciones']) {
      fireEvent.input(input, { target: { value } });
      await vi.advanceTimersByTimeAsync(SETTLED);
      expect(apiMock.searchCatalog).toHaveBeenCalledWith(value, expect.any(AbortSignal));
      expect(filterButtons()).toHaveLength(4);
    }
    fireEvent.keyDown(input, { key: 'Enter' });
    await vi.advanceTimersByTimeAsync(0);
    expect(apiMock.peekYouTube).toHaveBeenCalledTimes(1);
  });

  it.each(['Extremoduro', 'https://youtu.be/dQw4w9WgXcQ'])('classifies restored input %s consistently', async (q) => {
    routerMock.params = { q };
    render(() => <Search />);
    await vi.advanceTimersByTimeAsync(0);
    if (q === 'Extremoduro') {
      expect(apiMock.searchCatalog).toHaveBeenCalledWith(q, expect.any(AbortSignal));
      expect(apiMock.peekYouTube).not.toHaveBeenCalled();
    } else {
      expect(apiMock.peekYouTube).toHaveBeenCalled();
      expect(apiMock.searchCatalog).not.toHaveBeenCalled();
    }
  });

  it('bridges empty Musica results into YouTube search', async () => {
    render(() => <Search />);

    fireEvent.input(screen.getByPlaceholderText('What do you want to play?'), {
      target: { value: 'Oliver Heldens live set' },
    });
    await vi.advanceTimersByTimeAsync(SETTLED);

    await screen.findByText('Search on YouTube');
    fireEvent.click(screen.getByText('Search on YouTube'));

    await waitFor(() => expect(apiMock.searchYouTube).toHaveBeenCalledWith('Oliver Heldens live set', expect.any(AbortSignal)));
    expect(await screen.findByText('YouTube results')).toBeInTheDocument();
    expect(screen.getByText('Oliver Heldens Live Set')).toBeInTheDocument();
  });

  it('reconstructs an executed search from route parameters', async () => {
    routerMock.params = { q: 'Boards of Canada', tab: 'album' };
    render(() => <Search />);

    await waitFor(() => expect(apiMock.searchCatalog).toHaveBeenCalledWith(
      'Boards of Canada',
      expect.any(AbortSignal),
    ));
    expect(screen.getByDisplayValue('Boards of Canada')).toBeInTheDocument();
    expect(routerMock.setParams).toHaveBeenCalledWith(
      { q: 'Boards of Canada', domain: undefined, tab: 'album' },
      { replace: true },
    );
  });

  it('renders the complete neutral mixed response in one list', async () => {
    apiMock.searchCatalog.mockResolvedValue({
      items: [
        {
          id: 'youtube:track:one',
          type: 'track',
          source: 'youtube',
          title: 'El Toro Guapo',
          artist: 'El Fary',
          raw: { id: 'video000001', title: 'El Toro Guapo', artist: 'El Fary' },
        },
        {
          id: 'musicbrainz:artist:two',
          type: 'artist',
          source: 'musicbrainz',
          title: 'El Fary',
          subtitle: 'Artist',
        },
        {
          id: 'deezer:track:three',
          type: 'track',
          source: 'deezer',
          title: 'Fari',
          artist: 'Literal Artist',
        },
      ],
      sections: [],
    });
    render(() => <Search />);

    fireEvent.input(screen.getByPlaceholderText('What do you want to play?'), {
      target: { value: 'fari' },
    });
    await vi.advanceTimersByTimeAsync(SETTLED);

    expect(await screen.findByText('El Toro Guapo')).toBeInTheDocument();
    expect(screen.getByText('Literal Artist')).toBeInTheDocument();
    expect(screen.getAllByText('El Fary')).toHaveLength(2);
    expect(apiMock.searchYouTube).not.toHaveBeenCalled();
  });

  it('switches tabs by filtering the response it already has', async () => {
    // Every tab used to re-run the whole provider fan-out for a strictly
    // smaller answer than `type=all` had already returned.
    apiMock.searchCatalog.mockResolvedValue({
      items: [
        {
          id: 'deezer:track:one',
          type: 'track',
          source: 'deezer',
          title: 'Previous song',
          artist: 'Previous artist',
        },
        {
          id: 'deezer:artist:one',
          type: 'artist',
          source: 'deezer',
          title: 'Previous artist',
          subtitle: 'Artist',
        },
      ],
      sections: [
        { id: 'songs', layout: 'rows', item_ids: ['deezer:track:one'], total: 1 },
        { id: 'artists', layout: 'grid_round', item_ids: ['deezer:artist:one'], total: 1 },
      ],
    });
    render(() => <Search />);

    fireEvent.input(screen.getByPlaceholderText('What do you want to play?'), {
      target: { value: 'previous' },
    });
    await vi.advanceTimersByTimeAsync(SETTLED);
    expect(await screen.findByText('Previous song')).toBeInTheDocument();
    expect(completeQueries()).toHaveLength(1);

    fireEvent.click(screen.getByRole('button', { name: 'Artists' }));

    expect(await screen.findByText('Previous artist')).toBeInTheDocument();
    expect(screen.queryByText('Previous song')).not.toBeInTheDocument();
    expect(completeQueries()).toHaveLength(1);
    expect(routerMock.setParams).toHaveBeenLastCalledWith(
      { q: 'previous', domain: undefined, tab: 'artist' },
      { replace: true },
    );
  });

  it('leads with the top result the server picked, above a capped songs list', async () => {
    apiMock.searchCatalog.mockResolvedValue({
      top_result: 'deezer:artist:one',
      items: [
        {
          id: 'deezer:artist:one',
          type: 'artist',
          source: 'deezer',
          title: 'Radiohead',
          subtitle: 'Artist',
        },
        ...Array.from({ length: 8 }, (_, i) => ({
          id: `deezer:track:${i}`,
          type: 'track',
          source: 'deezer',
          title: `Song ${i}`,
          artist: 'Radiohead',
        })),
      ],
      sections: [
        { id: 'top', layout: 'hero', item_ids: ['deezer:artist:one'], total: 1 },
        {
          id: 'songs',
          layout: 'rows',
          item_ids: Array.from({ length: 8 }, (_, i) => `deezer:track:${i}`),
          total: 61,
        },
      ],
    });
    render(() => <Search />);

    fireEvent.input(screen.getByPlaceholderText('What do you want to play?'), {
      target: { value: 'radiohead' },
    });
    await vi.advanceTimersByTimeAsync(SETTLED);

    expect(await screen.findByText('Top result')).toBeInTheDocument();
    // The card says *what kind of thing* it is — that is the whole point of it.
    expect(screen.getByText('Artist')).toBeInTheDocument();
    expect(screen.getAllByText('Radiohead').length).toBeGreaterThan(0);
    // Five of the eight, with the count from the server's pre-cap total.
    expect(screen.getByText('Song 4')).toBeInTheDocument();
    expect(screen.queryByText('Song 5')).not.toBeInTheDocument();

    fireEvent.click(screen.getByRole('button', { name: 'See all 61 songs' }));

    expect(await screen.findByText('Song 5')).toBeInTheDocument();
    expect(completeQueries()).toHaveLength(1);
  });

  it('renders sections in the order the server sent them', async () => {
    // An album search leads with albums; the client used to hardcode
    // songs -> artists -> albums regardless of what was asked for.
    apiMock.searchCatalog.mockResolvedValue({
      items: [
        { id: 'deezer:album:1', type: 'album', source: 'deezer', title: 'In Rainbows', subtitle: 'Radiohead' },
        { id: 'deezer:artist:1', type: 'artist', source: 'deezer', title: 'Radiohead', subtitle: 'Artist' },
      ],
      sections: [
        { id: 'albums', layout: 'grid', item_ids: ['deezer:album:1'], total: 1 },
        { id: 'artists', layout: 'grid_round', item_ids: ['deezer:artist:1'], total: 1 },
      ],
    });
    render(() => <Search />);

    fireEvent.input(screen.getByPlaceholderText('What do you want to play?'), {
      target: { value: 'in rainbows' },
    });
    await vi.advanceTimersByTimeAsync(SETTLED);

    await screen.findByText('In Rainbows');
    const headings = screen.getAllByRole('heading', { level: 2 }).map((el) => el.textContent);
    expect(headings).toEqual(['Albums', 'Artists']);
  });

  it('uses a round card skeleton for a cold Artists tab', async () => {
    apiMock.searchCatalog.mockImplementation(() => new Promise(() => {}));
    routerMock.params = { q: 'artist query', tab: 'artist' };
    render(() => <Search />);

    await vi.advanceTimersByTimeAsync(SETTLED);

    expect(document.querySelector('[data-shape="round"]')).toBeInTheDocument();
  });

  it('renders entity recommendations and song rows on the empty search home', async () => {
    apiMock.getDiscoveryMusicFeed.mockResolvedValue({
      browse_sections: [{ id: 'artists', popular: false, items: [{ id: 'artist:1', type: 'artist', source: 'deezer', title: 'New Artist', external_ids: { deezer_artist_id: '1' } }] }],
      items: [{ id: 'song:2', title: 'New Track', artist: 'New Artist' }],
    });
    render(() => <Search />);
    await vi.advanceTimersByTimeAsync(0);
    expect(screen.getByRole('heading', { name: 'Artists to discover' })).toBeInTheDocument();
    expect(screen.getByText('New Track')).toBeInTheDocument();
    expect(apiMock.getDiscoveryMusicFeed).toHaveBeenCalled();
  });

  it('replaces the cold home when background enrichment finishes, then stops polling', async () => {
    apiMock.getDiscoveryMusicFeed.mockResolvedValueOnce({ items: [], revalidating: true })
      .mockResolvedValue({ browse_sections: [{ id: 'albums', popular: true, items: [{ id: 'album:1', type: 'album', source: 'deezer', title: 'Popular Album', artist: 'Artist', external_ids: { deezer_album_id: '1' } }] }] });
    render(() => <Search />);
    await vi.advanceTimersByTimeAsync(0);
    expect(screen.getByText('Finding artists and albums for you…')).toBeInTheDocument();
    await vi.advanceTimersByTimeAsync(15000);
    expect(screen.getByRole('heading', { name: 'Popular albums' })).toBeInTheDocument();
    expect(screen.getByText('Popular Album')).toBeInTheDocument();
    await vi.advanceTimersByTimeAsync(30000);
    expect(apiMock.getDiscoveryMusicFeed).toHaveBeenCalledTimes(2);
  });

  it('keeps available recommendations after a failed background request and offers retry', async () => {
    apiMock.getDiscoveryMusicFeed.mockResolvedValueOnce({ items: [{ id: 'song:1', title: 'Available Song', artist: 'Artist' }], revalidating: true })
      .mockRejectedValueOnce(new Error('offline')).mockResolvedValue({ items: [] });
    render(() => <Search />);
    await vi.advanceTimersByTimeAsync(15000);
    expect(screen.getByText('Available Song')).toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'Retry' }));
    expect(apiMock.getDiscoveryMusicFeed).toHaveBeenLastCalledWith(expect.any(AbortSignal), true);
  });

  it('cancels discovery polling when a query replaces the home', async () => {
    apiMock.getDiscoveryMusicFeed.mockResolvedValue({ items: [], revalidating: true });
    render(() => <Search />);
    await vi.advanceTimersByTimeAsync(0);
    fireEvent.input(screen.getByRole('searchbox'), { target: { value: 'Extremoduro' } });
    await vi.advanceTimersByTimeAsync(15000);
    expect(apiMock.getDiscoveryMusicFeed).toHaveBeenCalledTimes(1);
    expect(apiMock.getDiscoveryMusicFeed.mock.calls[0][0].aborted).toBe(true);
  });

  it('arrives on the feed, not in the field, even with a mouse', async () => {
    // Back from an album remounts Discover; focusing on mount reopened recent
    // searches over the feed every time and kept Space from pausing.
    const fine = vi.spyOn(window, 'matchMedia').mockImplementation((query) => ({
      matches: true, media: query, onchange: null, addListener: vi.fn(), removeListener: vi.fn(),
      addEventListener: vi.fn(), removeEventListener: vi.fn(), dispatchEvent: vi.fn(),
    }));
    localStorage.setItem('catalog_search_recents', JSON.stringify(['Marea']));
    render(() => <Search />);
    await vi.advanceTimersByTimeAsync(50);
    expect(screen.getByRole('searchbox')).not.toHaveFocus();
    expect(screen.queryByRole('button', { name: 'Marea' })).not.toBeInTheDocument();
    localStorage.removeItem('catalog_search_recents');
    fine.mockRestore();
  });

  it('brings the cursor along once when "/" asked for search', async () => {
    openSearch();
    const first = render(() => <Search />);
    await vi.advanceTimersByTimeAsync(50);
    expect(screen.getByRole('searchbox')).toHaveFocus();
    first.unmount();
    // The request was spent: returning later (Back from an album) shows the feed.
    render(() => <Search />);
    await vi.advanceTimersByTimeAsync(50);
    expect(screen.getByRole('searchbox')).not.toHaveFocus();
  });

  it('shows recent searches only while the empty field has focus', async () => {
    localStorage.setItem('catalog_search_recents', JSON.stringify(['Marea']));
    render(() => <Search />);
    expect(screen.queryByRole('button', { name: 'Marea' })).not.toBeInTheDocument();
    fireEvent.focus(screen.getByRole('searchbox'));
    fireEvent.click(screen.getByRole('button', { name: 'Marea' }));
    expect(apiMock.searchCatalog).toHaveBeenCalledWith('Marea', expect.any(AbortSignal));
    expect(screen.queryByRole('button', { name: 'Marea' })).not.toBeInTheDocument();
    localStorage.removeItem('catalog_search_recents');
  });

  it('removes one recent search from the dropdown without closing it', async () => {
    localStorage.setItem('catalog_search_recents', JSON.stringify(['Marea', 'Extremoduro']));
    render(() => <Search />);
    fireEvent.focus(screen.getByRole('searchbox'));
    fireEvent.click(screen.getByRole('button', { name: 'Remove “Marea” from recent searches' }));
    expect(screen.queryByRole('button', { name: 'Marea' })).not.toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Extremoduro' })).toBeInTheDocument();
    expect(JSON.parse(localStorage.getItem('catalog_search_recents') || '[]')).toEqual(['Extremoduro']);
    expect(apiMock.searchCatalog).not.toHaveBeenCalled();
    localStorage.removeItem('catalog_search_recents');
  });

  it('neither shows nor saves recent searches once history is off', async () => {
    setSearchHistoryEnabled(false);
    render(() => <Search />);
    const field = screen.getByRole('searchbox');
    fireEvent.focus(field);
    fireEvent.keyDown(field, { key: 'Enter', target: { value: 'Marea' } });
    expect(localStorage.getItem('catalog_search_recents')).toBeNull();
    fireEvent.input(field, { target: { value: '' } });
    fireEvent.focus(field);
    expect(screen.queryByText('Recent searches')).not.toBeInTheDocument();
    setSearchHistoryEnabled(true);
  });

  it('treats pasted YouTube URLs as exact YouTube items', async () => {
    render(() => <Search />);

    fireEvent.input(screen.getByPlaceholderText('What do you want to play?'), {
      target: { value: 'https://youtu.be/dQw4w9WgXcQ?t=42' },
    });
    await vi.advanceTimersByTimeAsync(SETTLED);

    await waitFor(() =>
      expect(apiMock.peekYouTube).toHaveBeenCalledWith('https://www.youtube.com/watch?v=dQw4w9WgXcQ', expect.any(AbortSignal)),
    );
    expect(await screen.findByText('Detected video')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: /Direct Video/ })).toBeInTheDocument();
    expect(apiMock.searchCatalog).not.toHaveBeenCalled();
  });

  it('keeps DJ search results available without speculatively resolving their stream URLs', async () => {
    storeMock.djActive = true;
    render(() => <Search />);
    fireEvent.input(screen.getByPlaceholderText('What do you want to play?'), {
      target: { value: 'https://youtu.be/dQw4w9WgXcQ' },
    });
    await vi.advanceTimersByTimeAsync(SETTLED);
    expect(screen.getByRole('button', { name: /Direct Video/ })).toBeInTheDocument();
    expect(apiMock.prefetchPreviews).not.toHaveBeenCalled();
    expect(apiMock.resolveCatalogItem).not.toHaveBeenCalled();
  });

  it('opens a shared identity as the only result and plays the recipient preview', async () => {
    const encoded = encodeTrackCapsule({
      v: 1,
      kind: 'music',
      yt: 'dQw4w9WgXcQ',
      title: 'Shared title',
      artist: 'Shared artist',
    });
    window.location.hash = `#/search?shared=${encoded}`;

    render(() => <Search />);

    expect(await screen.findByText('Shared with you')).toBeInTheDocument();
    expect(screen.getByDisplayValue('Shared title — Shared artist')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Direct Video' })).toBeInTheDocument();
    expect(apiMock.searchCatalog).not.toHaveBeenCalled();
    expect(apiMock.searchYouTube).not.toHaveBeenCalled();

    fireEvent.click(screen.getByRole('button', { name: 'Direct Video' }));
    expect(storeMock.playTrack).toHaveBeenCalledWith(
      expect.objectContaining({ id: 'dQw4w9WgXcQ', source: 'preview' }),
    );
  });

  it('reuses the local track only when youtube_id matches exactly', async () => {
    storeMock.library = [
      {
        id: 'local-track',
        title: 'My local title',
        artist: 'My local artist',
        youtube_id: 'dQw4w9WgXcQ',
      },
    ];
    const encoded = encodeTrackCapsule({
      v: 1,
      kind: 'music',
      yt: 'dQw4w9WgXcQ',
      title: 'Shared title',
      artist: 'Shared artist',
    });
    window.location.hash = `#/search?shared=${encoded}`;

    render(() => <Search />);
    fireEvent.click(await screen.findByRole('button', { name: 'My local title' }));

    expect(apiMock.peekYouTube).not.toHaveBeenCalled();
    expect(storeMock.playTrack).toHaveBeenCalledWith(
      expect.objectContaining({ id: 'local-track', youtube_id: 'dQw4w9WgXcQ' }),
    );
  });

  it('shows an exact-version error without substituting search results', async () => {
    apiMock.peekYouTube.mockResolvedValue(null);
    const encoded = encodeTrackCapsule({
      v: 1,
      kind: 'music',
      yt: 'dQw4w9WgXcQ',
      title: 'Gone',
      artist: 'Artist',
    });
    window.location.hash = `#/search?shared=${encoded}`;

    render(() => <Search />);

    expect(await screen.findByText(/exact shared version is unavailable/i)).toBeInTheDocument();
    expect(apiMock.searchCatalog).not.toHaveBeenCalled();
    expect(apiMock.searchYouTube).not.toHaveBeenCalled();
  });

  it('titles the page with a heading on the desktop shell', () => {
    shellMock.desktop = true;
    render(() => <><Search /><PageIndicator /></>);
    expect(screen.getByRole('heading', { level: 1, name: 'Discover' })).toHaveAttribute('data-page-indicator');
  });

  it('places the Discover refresh control beside the search field on desktop and hides it while searching', async () => {
    shellMock.desktop = true;
    apiMock.getDiscoveryMusicFeed
      .mockResolvedValueOnce({
        items: [{ id: 'deezer:1', title: 'Initial Pick', artist: 'Artist', source: 'deezer' }],
        browse_sections: [],
      })
      .mockResolvedValueOnce({
        items: [{ id: 'deezer:2', title: 'Rotated Pick', artist: 'Artist Two', source: 'deezer' }],
        browse_sections: [],
      });

    render(() => <Search />);
    expect(await screen.findByText('Initial Pick')).toBeInTheDocument();

    const refreshBtn = screen.getByRole('button', { name: 'Refresh' });
    expect(refreshBtn.closest('[data-page-toolbar]')).toContainElement(screen.getByRole('searchbox'));
    expect(within(screen.getByTestId('search-discovery')).queryByRole('button', { name: 'Refresh' })).toBeNull();

    fireEvent.click(refreshBtn);
    expect(await screen.findByText('Rotated Pick')).toBeInTheDocument();
    expect(apiMock.getDiscoveryMusicFeed).toHaveBeenCalledTimes(2);
    expect(apiMock.getDiscoveryMusicFeed.mock.calls[1][1]).toBe(true);

    fireEvent.input(screen.getByRole('searchbox'), { target: { value: 'platero' } });
    expect(screen.queryByRole('button', { name: 'Refresh' })).not.toBeInTheDocument();
  });

  it('explains an empty filter from its own results and returns to all of them', async () => {
    // The response has an artist and no songs: the Songs filter used to draw
    // nothing at all, because only the whole response was checked for emptiness.
    apiMock.searchCatalog.mockResolvedValue({
      items: [{ id: 'deezer:artist:1', type: 'artist', source: 'deezer', title: 'Marea', subtitle: 'Artist' }],
      sections: [{ id: 'artists', layout: 'grid_round', item_ids: ['deezer:artist:1'], total: 1 }],
    });
    render(() => <Search />);
    fireEvent.input(screen.getByRole('searchbox'), { target: { value: 'marea' } });
    await vi.advanceTimersByTimeAsync(SETTLED);
    fireEvent.click(screen.getByRole('button', { name: 'Songs' }));
    expect(screen.getByText(/No songs for this search/)).toBeInTheDocument();
    expect(screen.queryByText(/No Music results/)).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'Show all results' }));
    expect(screen.getByRole('button', { name: 'All' })).toHaveAttribute('aria-pressed', 'true');
    expect(screen.getByText('Marea')).toBeInTheDocument();
  });

  it('asks for a second character instead of reporting no results', async () => {
    render(() => <Search />);
    fireEvent.input(screen.getByRole('searchbox'), { target: { value: 'm' } });
    await vi.advanceTimersByTimeAsync(SETTLED);
    expect(screen.getByText('Type at least two characters to search.')).toBeInTheDocument();
    expect(screen.queryByText(/No Music results/)).not.toBeInTheDocument();
    expect(screen.queryByRole('group', { name: 'Filter results' })).not.toBeInTheDocument();
    expect(apiMock.searchCatalog).not.toHaveBeenCalled();
  });

  it('offers a way back to Music search from the YouTube mode it switched to', async () => {
    render(() => <Search />);
    fireEvent.input(screen.getByRole('searchbox'), { target: { value: 'rare bootleg' } });
    await vi.advanceTimersByTimeAsync(SETTLED);
    fireEvent.click(await screen.findByText('Search on YouTube'));
    expect(await screen.findByText('Searching YouTube')).toBeInTheDocument();
    expect(routerMock.setParams).toHaveBeenLastCalledWith(expect.objectContaining({ domain: 'youtube' }), { replace: true });

    fireEvent.click(screen.getByRole('button', { name: 'Back to Music search' }));
    // The Music answer for this query is cached; it comes back without a request.
    expect(screen.getByText(/No Music results/)).toBeInTheDocument();
    expect(completeQueries()).toHaveLength(1);
    expect(screen.queryByText('Searching YouTube')).not.toBeInTheDocument();
    expect(routerMock.setParams).toHaveBeenLastCalledWith(expect.objectContaining({ domain: undefined }), { replace: true });
    expect(filterButtons()).toHaveLength(4);
  });

  it('keeps suggestions while focus moves into them and drops them when focus leaves', async () => {
    apiMock.suggest.mockResolvedValue(['rare bootleg live']);
    routerMock.params = { domain: 'youtube' };
    render(() => <Search />);
    const field = screen.getByRole('searchbox');
    field.focus();
    fireEvent.input(field, { target: { value: 'rare bootleg' } });
    await vi.advanceTimersByTimeAsync(130);
    const suggestion = screen.getByRole('button', { name: 'rare bootleg live' });
    // Tab: the field blurs and the suggestion, in the same box, takes focus.
    suggestion.focus();
    expect(screen.getByRole('button', { name: 'rare bootleg live' })).toHaveFocus();
    suggestion.blur();
    expect(screen.queryByRole('button', { name: 'rare bootleg live' })).not.toBeInTheDocument();
  });

  it('emits music_search_played for active search plays and not for Discover home plays', async () => {
    apiMock.getDiscoveryMusicFeed.mockResolvedValue({
      items: [{ id: 'deezer:1', title: 'Home Song', artist: 'Home Artist', source: 'deezer', external_ids: { deezer_id: '1' } }],
      browse_sections: [],
    });
    apiMock.resolveCatalogItem.mockResolvedValue({ video_id: 'vid11111111' });
    apiMock.searchCatalog.mockResolvedValue({
      items: [{ id: 'deezer:track:9', type: 'track', source: 'deezer', title: 'Search Song', artist: 'Search Artist', album: 'Search Album', duration: 200, external_ids: { deezer_id: '9' } }],
      sections: [{ id: 'songs', layout: 'rows', item_ids: ['deezer:track:9'], total: 1 }],
    });

    render(() => <Search />);
    fireEvent.click(await screen.findByText('Home Song'));
    expect(apiMock.emitDiscoveryEvent).not.toHaveBeenCalled();

    fireEvent.input(screen.getByRole('searchbox'), { target: { value: 'search artist' } });
    await vi.advanceTimersByTimeAsync(SETTLED);
    fireEvent.click(await screen.findByText('Search Song'));

    await waitFor(() => expect(apiMock.emitDiscoveryEvent).toHaveBeenCalledWith(
      'music_search_played',
      expect.objectContaining({
        media_type: 'music_track',
        title: 'Search Song',
        artist: 'Search Artist',
        album: 'Search Album',
        source: 'search',
      }),
    ));
  });
});

describe('Search answers in stages', () => {
  type Ask = { query: string; stage?: 'quick'; signal: AbortSignal; resolve: (value: unknown) => void; reject: (error: Error) => void };
  let asks: Ask[];
  const ask = (query: string, stage?: 'quick') => asks.findLast((one) => one.query === query && one.stage === stage)!;
  const song = (id: string, title = id, extra = {}) => ({ id, type: 'track', source: 'deezer', title, artist: 'Band', ...extra });
  const artist = (id: string, title = id) => ({ id, type: 'artist', source: 'deezer', title, subtitle: 'Artist' });
  const answer = (...items: Array<{ id: string; type: string }>) => ({
    items,
    sections: [
      { id: 'songs', layout: 'rows', item_ids: items.filter((item) => item.type === 'track').map((item) => item.id) },
      { id: 'artists', layout: 'grid_round', item_ids: items.filter((item) => item.type === 'artist').map((item) => item.id) },
    ],
  });
  const flush = () => vi.advanceTimersByTimeAsync(0);
  const type = (value: string) => fireEvent.input(screen.getByRole('searchbox'), { target: { value } });
  const region = () => document.querySelector<HTMLElement>('[data-search-results]');
  const skeleton = () => document.querySelector('[data-skeleton-row], [data-skeleton-cards]');
  const row = (title: string) => screen.getByRole('button', { name: title });
  const reply = async (one: Ask, value: unknown) => { one.resolve(value); await flush(); };
  /** Type a query and answer it in full. */
  const search = async (query: string, value: unknown) => {
    type(query);
    await vi.advanceTimersByTimeAsync(SETTLED);
    await reply(ask(query), value);
  };

  beforeEach(() => {
    setLocale('en');
    resetDiscoveryFeed();
    clearSearchCache();
    resetSearchPace();
    vi.useFakeTimers();
    storeMock.library = [];
    storeMock.djActive = false;
    routerMock.params = {};
    window.location.hash = '#/search';
    asks = [];
    apiMock.getDiscoveryMusicFeed.mockResolvedValue({ items: [], browse_sections: [] });
    apiMock.emitDiscoveryEvent.mockResolvedValue({ status: 'ok' });
    apiMock.suggest.mockResolvedValue([]);
    apiMock.resolveCatalogItem.mockResolvedValue({});
    apiMock.searchCatalog.mockImplementation((query, signal, stage) => new Promise((resolve, reject) => {
      asks.push({ query, stage, signal, resolve, reject });
    }));
  });

  afterEach(() => {
    vi.useRealTimers();
    vi.clearAllMocks();
  });

  it('asks for the quick answer first and the complete one once typing stops', async () => {
    render(() => <Search />);
    type('be');
    await vi.advanceTimersByTimeAsync(QUICK_DELAY_MS - 1);
    type('bea');
    await vi.advanceTimersByTimeAsync(QUICK_DELAY_MS);
    expect(asks.map(({ query, stage }) => [query, stage])).toEqual([['bea', 'quick']]);
    await vi.advanceTimersByTimeAsync(COMPLETE_DELAY_MS - QUICK_DELAY_MS);
    expect(asks.map(({ query, stage }) => [query, stage])).toEqual([['bea', 'quick'], ['bea', undefined]]);
  });

  it('keeps the previous results, marked busy, until the next query has something to show', async () => {
    render(() => <Search />);
    await search('beat', answer(song('Old song')));
    expect(region()).toHaveAttribute('aria-busy', 'false');

    type('beatl');
    expect(screen.getByText('Old song')).toBeInTheDocument();
    expect(region()).toHaveAttribute('aria-busy', 'true');
    const loading = screen.getByRole('status', { name: 'Loading…' });
    type('beatle');
    // One announcement for the word, not one per letter.
    expect(screen.getByRole('status', { name: 'Loading…' })).toBe(loading);
    await vi.advanceTimersByTimeAsync(SETTLED);
    expect(screen.getByText('Old song')).toBeInTheDocument();
    expect(skeleton()).toBeNull();

    await reply(ask('beatle', 'quick'), answer(song('Quick song')));
    expect(screen.queryByText('Old song')).not.toBeInTheDocument();
    expect(screen.getByText('Quick song')).toBeInTheDocument();
    // This query's own results, though the providers are still being asked.
    expect(region()).toHaveAttribute('aria-busy', 'false');
    expect(screen.getByRole('status', { name: 'Loading…' })).toBeInTheDocument();

    await reply(ask('beatle'), answer(song('Quick song'), song('Full song')));
    expect(screen.getByText('Full song')).toBeInTheDocument();
    expect(screen.queryByRole('status', { name: 'Loading…' })).not.toBeInTheDocument();
  });

  it('plays what a row shows while the row still belongs to the previous query', async () => {
    render(() => <Search />);
    await search('beat', answer(song('one', 'Shown song', { source: 'youtube', raw: { id: 'video000001' } })));
    type('beatles');
    expect(region()).toHaveAttribute('aria-busy', 'true');
    fireEvent.click(row('Shown song'));
    expect(storeMock.playTrack).toHaveBeenCalledWith(expect.objectContaining({ id: 'video000001', title: 'Shown song' }));
  });

  it('says there are no results only once the complete answer is empty', async () => {
    render(() => <Search />);
    await search('beat', answer(song('Old song')));
    type('beatzzz');
    await vi.advanceTimersByTimeAsync(SETTLED);
    await reply(ask('beatzzz', 'quick'), answer());
    expect(screen.getByText('Old song')).toBeInTheDocument();
    expect(screen.queryByText(/No Music results/)).not.toBeInTheDocument();
    await reply(ask('beatzzz'), answer());
    expect(screen.queryByText('Old song')).not.toBeInTheDocument();
    expect(screen.getByText(/No Music results/)).toBeInTheDocument();

    // And the next query is unanswered, not empty.
    type('beatzzzz');
    expect(screen.queryByText(/No Music results/)).not.toBeInTheDocument();
    expect(skeleton()).not.toBeNull();
  });

  it('judges a quick answer by the active filter', async () => {
    render(() => <Search />);
    await search('beat', answer(song('Old song'), artist('Old artist')));
    fireEvent.click(screen.getByRole('button', { name: 'Artists' }));
    type('beatles');
    await vi.advanceTimersByTimeAsync(SETTLED);
    await reply(ask('beatles', 'quick'), answer(song('Quick song')));
    expect(screen.getByText('Old artist')).toBeInTheDocument();
    await reply(ask('beatles'), answer(song('Quick song'), artist('New artist')));
    expect(screen.getByText('New artist')).toBeInTheDocument();
    expect(screen.queryByText('Old artist')).not.toBeInTheDocument();
  });

  it('never shows an answer of an earlier query, or a quick one after the complete one', async () => {
    render(() => <Search />);
    type('beat');
    await vi.advanceTimersByTimeAsync(SETTLED);
    const late = [ask('beat', 'quick'), ask('beat')];
    type('beatles');
    expect(late.every((one) => one.signal.aborted)).toBe(true);
    for (const one of late) await reply(one, answer(song('Late song')));
    expect(screen.queryByText('Late song')).not.toBeInTheDocument();

    await vi.advanceTimersByTimeAsync(SETTLED);
    await reply(ask('beatles'), answer(song('Full song')));
    await reply(ask('beatles', 'quick'), answer(song('Slow quick song')));
    expect(screen.getByText('Full song')).toBeInTheDocument();
    expect(screen.queryByText('Slow quick song')).not.toBeInTheDocument();
  });

  it('keeps a quick answer when the complete one fails, and offers to try again', async () => {
    render(() => <Search />);
    type('beatles');
    await vi.advanceTimersByTimeAsync(SETTLED);
    await reply(ask('beatles', 'quick'), answer(song('Quick song')));
    ask('beatles').reject(new Error('offline'));
    await flush();
    expect(screen.getByText('Quick song')).toBeInTheDocument();
    expect(screen.getByText(/could not be completed/)).toBeInTheDocument();
    expect(screen.queryByRole('status', { name: 'Loading…' })).not.toBeInTheDocument();

    fireEvent.click(screen.getByRole('button', { name: 'Retry' }));
    expect(screen.getByText('Quick song')).toBeInTheDocument();
    expect(screen.queryByText(/could not be completed/)).not.toBeInTheDocument();
    await reply(ask('beatles'), answer(song('Quick song'), song('Full song')));
    expect(screen.getByText('Full song')).toBeInTheDocument();
  });

  it('reports a failure, a timeout included, instead of leaving another query’s results', async () => {
    render(() => <Search />);
    await search('beat', answer(song('Old song')));
    type('beatles');
    await vi.advanceTimersByTimeAsync(SETTLED);
    ask('beatles').reject(new DOMException('timed out', 'AbortError'));
    await flush();
    expect(screen.queryByText('Old song')).not.toBeInTheDocument();
    expect(screen.getByText(/could not be completed/)).toBeInTheDocument();
    expect(screen.queryByText(/No Music results/)).not.toBeInTheDocument();
  });

  it.each(['Song A', 'Song B'])('keeps the elements and the focus of rows that stay when the complete answer arrives: %s', async (focused) => {
    render(() => <Search />);
    type('beatles');
    await vi.advanceTimersByTimeAsync(SETTLED);
    await reply(ask('beatles', 'quick'), answer(song('a', 'Song A'), song('b', 'Song B'), artist('x', 'Artist X')));
    const kept = row(focused);
    const card = screen.getByText('Artist X');
    kept.focus();
    // New first row, the two others swapped, and a fact the quick answer lacked.
    await reply(ask('beatles'), answer(song('c', 'Song C'), song('b', 'Song B', { duration: 61 }), song('a', 'Song A'), artist('x', 'Artist X')));
    expect(screen.getAllByRole('button', { name: /^Song [ABC]$/ }).map((el) => el.getAttribute('aria-label')))
      .toEqual(['Song C', 'Song B', 'Song A']);
    expect(row(focused)).toBe(kept);
    expect(kept).toHaveFocus();
    expect(screen.getByText('1:01')).toBeInTheDocument();
    expect(screen.getByText('Artist X')).toBe(card);
  });

  it('does not touch the page when both stages give the same answer', async () => {
    render(() => <Search />);
    type('beatles');
    await vi.advanceTimersByTimeAsync(SETTLED);
    const same = () => answer(song('a', 'Song A'), artist('x', 'Artist X'));
    await reply(ask('beatles', 'quick'), same());
    const changes: MutationRecord[] = [];
    const observer = new MutationObserver((records) => changes.push(...records));
    observer.observe(region()!, { childList: true, subtree: true, attributes: true, characterData: true });
    await reply(ask('beatles'), same());
    changes.push(...observer.takeRecords());
    observer.disconnect();
    expect(changes).toEqual([]);
  });

  it('holds the complete answer back while a row is pressed', async () => {
    render(() => <Search />);
    type('beatles');
    await vi.advanceTimersByTimeAsync(SETTLED);
    await reply(ask('beatles', 'quick'), answer(song('Quick song')));
    fireEvent.pointerDown(row('Quick song'), { pointerId: 1, button: 0 });
    await reply(ask('beatles'), answer(song('Full song')));
    await vi.advanceTimersByTimeAsync(5000);
    expect(screen.getByText('Quick song')).toBeInTheDocument();
    fireEvent.pointerUp(window, { pointerId: 1 });
    // The click that follows still finds its row.
    expect(screen.getByText('Quick song')).toBeInTheDocument();
    await vi.advanceTimersByTimeAsync(RELEASE_GRACE_MS);
    expect(screen.queryByText('Quick song')).not.toBeInTheDocument();
    expect(screen.getByText('Full song')).toBeInTheDocument();
  });

  it('shows a kept answer at once, asks again after a minute, and never keeps a quick one', async () => {
    const first = render(() => <Search />);
    await search('beatles', answer(song('a', 'Song A')));
    type('beatles live');
    await vi.advanceTimersByTimeAsync(QUICK_DELAY_MS);
    await reply(ask('beatles live', 'quick'), answer(song('Quick song')));
    first.unmount();

    const asked = asks.length;
    routerMock.params = { q: 'beatles' };
    const second = render(() => <Search />);
    expect(screen.getByText('Song A')).toBeInTheDocument();
    expect(asks).toHaveLength(asked);
    second.unmount();

    await vi.advanceTimersByTimeAsync(120_000);
    const third = render(() => <Search />);
    const kept = row('Song A');
    // In the background: no skeleton, no loading bar, no quick stage.
    expect(asks.slice(asked).map(({ query, stage }) => [query, stage])).toEqual([['beatles', undefined]]);
    expect(screen.queryByRole('status', { name: 'Loading…' })).not.toBeInTheDocument();
    await reply(ask('beatles'), answer(song('a', 'Song A'), song('b', 'Song B')));
    expect(screen.getByText('Song B')).toBeInTheDocument();
    expect(row('Song A')).toBe(kept);
    third.unmount();

    routerMock.params = { q: 'beatles live' };
    render(() => <Search />);
    expect(screen.queryByText('Quick song')).not.toBeInTheDocument();
    expect(ask('beatles live')).toBeDefined();
  });

  it('keeps showing an older answer when it cannot be renewed', async () => {
    const first = render(() => <Search />);
    await search('beatles', answer(song('Song A')));
    first.unmount();
    await vi.advanceTimersByTimeAsync(120_000);
    routerMock.params = { q: 'beatles' };
    render(() => <Search />);
    ask('beatles').reject(new Error('offline'));
    await flush();
    expect(screen.getByText('Song A')).toBeInTheDocument();
    expect(screen.queryByText(/could not be completed/)).not.toBeInTheDocument();
  });

  it('warms up only the complete answer of a query that stopped changing', async () => {
    const playable = (id: string) => song(id, id, { source: 'youtube', raw: { id } });
    render(() => <Search />);
    type('beat');
    await vi.advanceTimersByTimeAsync(SETTLED);
    await reply(ask('beat', 'quick'), answer(song('Unmatched quick')));
    expect(apiMock.resolveCatalogItem).not.toHaveBeenCalled();
    await reply(ask('beat'), answer(song('Unmatched full')));
    expect(apiMock.resolveCatalogItem).toHaveBeenCalledTimes(1);
    expect(apiMock.resolveCatalogItem).toHaveBeenCalledWith(expect.objectContaining({ title: 'Unmatched full' }));

    await search('beatles', answer(playable('warmvideo01')));
    expect(apiMock.prefetchPreviews).toHaveBeenCalledWith(['warmvideo01'], false);
    const warmed = apiMock.prefetchPreviews.mock.calls.length;
    // Passing through a kept query on the way to another warms nothing.
    clearSearchCache();
    type('beatle');
    await vi.advanceTimersByTimeAsync(QUICK_DELAY_MS);
    await reply(ask('beatle', 'quick'), answer(playable('warmvideo02')));
    type('beatl');
    await vi.advanceTimersByTimeAsync(QUICK_DELAY_MS);
    expect(apiMock.prefetchPreviews.mock.calls).toHaveLength(warmed);
  });

  it('asks nothing new for a space, a capital or Enter on a query under way', async () => {
    render(() => <Search />);
    type('beatles');
    await vi.advanceTimersByTimeAsync(SETTLED);
    type('Beatles ');
    fireEvent.keyDown(screen.getByRole('searchbox'), { key: 'Enter' });
    await vi.advanceTimersByTimeAsync(SETTLED);
    expect(asks).toHaveLength(2);
    await reply(ask('beatles'), answer(song('Full song')));
    expect(screen.getByText('Full song')).toBeInTheDocument();
    expect(region()).toHaveAttribute('aria-busy', 'false');
  });

  it('drops the results when the field is cleared or the search moves to YouTube', async () => {
    render(() => <Search />);
    await search('beatles', answer(song('Song A')));
    type('b');
    expect(screen.queryByText('Song A')).not.toBeInTheDocument();
    expect(screen.getByText(/at least two characters/)).toBeInTheDocument();
    await search('beatles', answer(song('Song A')));
    type('yt: beatles');
    expect(screen.queryByText('Song A')).not.toBeInTheDocument();
    expect(screen.queryByRole('status', { name: 'Loading…' })).not.toBeInTheDocument();
  });
});

// Navigation behavior is covered by the router integration and browser tests.
vi.mock('../../shell/NavigationMenu', () => ({ NavigationMenuButton: () => null }));
