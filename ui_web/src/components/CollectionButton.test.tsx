/** @jsxImportSource solid-js */
import { describe, it, expect, vi, beforeEach } from 'vitest';
import { render, fireEvent } from '@solidjs/testing-library';

const { actions, held } = vi.hoisted(() => ({
  actions: { toggleSaved: vi.fn(), downloadSaved: vi.fn() },
  held: { saved: false, owned: false, downloading: false, percent: null as number | null },
}));

vi.mock('../stores', () => ({
  actions,
  isSavedKeys: () => held.saved,
  ownedTrackForKeys: () => (held.owned ? { id: 'lib1', title: 'Song', artist: 'A' } : null),
  isFavouriteKeys: () => false,
  downloadForKeys: () => (held.downloading ? { id: 'dl', status: 'downloading', video_id: 'vid', progress_percent: held.percent } : null),
}));
vi.mock('../lib/i18n', () => ({ t: (key: string) => key }));

import { CollectionButton } from './CollectionButton';

const entry = { keys: ['yt:vid'], title: 'Weightless', artist: 'Marconi Union' };

beforeEach(() => {
  vi.clearAllMocks();
  held.saved = false;
  held.owned = false;
  held.downloading = false;
  held.percent = null;
});

describe('CollectionButton — the two halves of having a song', () => {
  it('offers to claim a song it does not hold, without downloading anything', () => {
    const { getByRole } = render(() => <CollectionButton entry={entry} />);
    const button = getByRole('button');

    expect(button).toHaveAttribute('data-state', 'unsaved');
    expect(button).toHaveAttribute('aria-label', 'collection.save');

    fireEvent.click(button);
    expect(actions.toggleSaved).toHaveBeenCalledWith(entry);
    expect(actions.downloadSaved).not.toHaveBeenCalled();
  });

  it('offers the file once the song is in the library — the second, separate step', () => {
    held.saved = true;
    const { getByRole } = render(() => <CollectionButton entry={entry} />);
    const button = getByRole('button');

    expect(button).toHaveAttribute('data-state', 'streaming');
    expect(button).toHaveAttribute('aria-label', 'collection.download');

    fireEvent.click(button);
    expect(actions.downloadSaved).toHaveBeenCalledWith(entry);
    expect(actions.toggleSaved).not.toHaveBeenCalled();
  });

  it('lets a surface do the downloading when it knows how', () => {
    held.saved = true;
    const onDownload = vi.fn();
    const { getByRole } = render(() => <CollectionButton entry={entry} onDownload={onDownload} />);

    fireEvent.click(getByRole('button'));
    expect(onDownload).toHaveBeenCalled();
    expect(actions.downloadSaved).not.toHaveBeenCalled();
  });

  it('states ownership rather than offering it: the tick does nothing', () => {
    held.saved = true;
    held.owned = true;
    const { getByRole } = render(() => <CollectionButton entry={entry} />);
    const button = getByRole('button');

    expect(button).toHaveAttribute('data-state', 'owned');
    expect(button).toBeDisabled();

    fireEvent.click(button);
    expect(actions.toggleSaved).not.toHaveBeenCalled();
    expect(actions.downloadSaved).not.toHaveBeenCalled();
  });

  it('takes no space on a downloaded row — no tick, and no box where one was', () => {
    held.saved = true;
    held.owned = true;
    const { container, queryByRole } = render(() => <CollectionButton entry={entry} hideOwned />);

    expect(queryByRole('button')).toBeNull();
    expect(container.firstElementChild).toBeNull();
  });

  it('shows the download filling while it is in flight, offering nothing to press', () => {
    held.saved = true;
    held.downloading = true;
    held.percent = 42;
    const { queryByRole, getByRole } = render(() => <CollectionButton entry={entry} />);

    expect(queryByRole('button')).toBeNull();
    const ring = getByRole('progressbar', { name: 'collection.downloading' });
    expect(ring).toHaveAttribute('aria-valuenow', '42');
  });

  it('turns without a percent while the engine has not reported one', () => {
    held.saved = true;
    held.downloading = true;
    const { getByRole } = render(() => <CollectionButton entry={entry} />);

    expect(getByRole('progressbar')).not.toHaveAttribute('aria-valuenow');
  });

  it('spins for a surface arranging its own download, before any queue exists', () => {
    // A catalog row has to be matched to a video first; the row must not keep
    // offering the arrow while that round trip is in the air.
    held.saved = true;
    const { queryByRole } = render(() => <CollectionButton entry={entry} busy />);

    expect(queryByRole('button')).toBeNull();
  });
});
