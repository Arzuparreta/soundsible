import { fireEvent, render, screen, waitFor } from '@solidjs/testing-library';
import { Route, Router } from '@solidjs/router';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import Library, { type LibraryCollectionView } from './Library';
import { setState } from '../../stores/core';
import { api } from '../../lib/api';
import { setLocale } from '../../lib/i18n';
import type { CatalogAlbum } from '../../types/music';

vi.mock('../components/ArtistGrid', () => ({ default: () => <p>Artist grid</p> }));
vi.mock('../components/AlbumGrid', () => ({ default: () => <p>Album grid</p> }));
vi.mock('../components/TrackList', () => ({ default: () => <p>Songs</p> }));
vi.mock('../components/LibrarySearchResults', () => ({ default: () => null }));

beforeEach(() => {
  setLocale('en');
  window.history.replaceState({}, '', '/');
  setState('loading', false);
  setState('libraryError', false);
  setState('catalog', { artists: [], loading: false, ready: true });
});
afterEach(() => vi.restoreAllMocks());
const show = (view: LibraryCollectionView) => render(() => (
  <Router><Route path="*" component={() => <Library view={view} />} /></Router>
));

describe('library initial feedback', () => {
  it('shows artist placeholders until the catalog arrives, never a false empty state', async () => {
    window.history.replaceState({}, '', '/artists');
    setState('catalog', 'loading', true);
    show('artists');
    expect(screen.getByRole('status')).toBeInTheDocument();
    expect(screen.queryByText('Artist grid')).toBeNull();
    setState('catalog', { loading: false, artists: [{ id: 'a', name: 'Artist', track_count: 1, album_count: 1, cover_track_id: 'track' }] });
    await screen.findByText('Artist grid');
    expect(screen.queryByRole('status', { name: 'Loading…' })).toBeNull();
  });

  it('shows album placeholders while pending and offers retry on failure', async () => {
    let reject!: (error: Error) => void;
    const request = vi.spyOn(api, 'getLibraryAlbums').mockImplementationOnce(() => new Promise<CatalogAlbum[]>((_yes, no) => { reject = no; })).mockResolvedValue([]);
    window.history.replaceState({}, '', '/albums');
    show('albums');
    expect(screen.getByRole('status')).toBeInTheDocument();
    reject(new Error('offline'));
    const retry = await screen.findByRole('button', { name: 'Retry' });
    fireEvent.click(retry);
    await waitFor(() => expect(request).toHaveBeenCalledTimes(2));
    await waitFor(() => expect(screen.queryByRole('button', { name: 'Retry' })).toBeNull());
    expect(screen.queryByRole('status', { name: 'Loading…' })).toBeNull();
  });

  it('moves song selection and Select all inside the top 3-dot options menu', async () => {
    window.history.replaceState({}, '', '/songs');
    setState('library', [
      { id: 't1', title: 'Track One', artist: 'Artist', album: 'Album', duration: 120 },
      { id: 't2', title: 'Track Two', artist: 'Artist', album: 'Album', duration: 140 },
    ]);
    const { OverlayOutlet } = await import('../../lib/overlay');
    const { AppBar } = await import('../../shell/AppBar');
    render(() => (
      <>
        <Router>
          <Route path="*" component={() => <><AppBar /><Library view="songs" /></>} />
        </Router>
        <OverlayOutlet />
      </>
    ));

    expect(screen.queryByRole('button', { name: 'Select' })).toBeNull();
    fireEvent.click(screen.getByRole('button', { name: 'Options' }));
    expect(await screen.findByRole('menu')).toBeInTheDocument();
    const selectAll = await screen.findByRole('menuitem', { name: 'Select all' });
    fireEvent.click(selectAll);
    await waitFor(() => expect(screen.queryByRole('menu')).toBeNull());

    fireEvent.click(screen.getByRole('button', { name: 'Options' }));
    expect(await screen.findByText('2 selected')).toBeInTheDocument();
    expect(await screen.findByRole('menuitem', { name: 'Clear' })).toBeInTheDocument();
    expect(await screen.findByRole('menuitem', { name: 'Add to playlist' })).toBeInTheDocument();
    fireEvent.click(screen.getByRole('menuitem', { name: 'Done' }));
    await waitFor(() => expect(screen.queryByRole('menu')).toBeNull());
  });
});
