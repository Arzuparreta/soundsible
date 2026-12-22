import { beforeEach, describe, expect, it, vi } from 'vitest';
import { leavePodcast, podcastPage, searchPage } from './contentPages';
import { api } from '../../lib/api';
import { readHandshake, forgetHandshake } from '../../lib/contract';
import { request } from '../../lib/http';

vi.mock('../../lib/api', () => ({ api: { unsubscribePodcast: vi.fn(), searchCatalog: vi.fn() } }));
vi.mock('../../lib/http', () => ({ request: vi.fn() }));

describe('podcast station commands', () => {
  beforeEach(() => {
    vi.resetAllMocks();
    forgetHandshake();
  });

  it('uses the Ref from the active subscription and supplies an idempotency key', async () => {
    vi.mocked(request).mockResolvedValueOnce({ contract: { served: [1] } });
    await readHandshake();
    vi.mocked(request).mockResolvedValueOnce({
      ref: 'show:opaque',
      sections: [{ id: 'episodes', cards: [
        { ref: 'episode:allowed', title: 'Allowed', actions: ['download'], episode: { guid: '1', enclosure: 'https://example.test/1.mp3' } },
        { ref: 'episode:external', title: 'External', actions: [], episode: { guid: '2', enclosure: 'https://example.test/2.mp3' } },
      ] }],
      show: { subscription_id: 'feed', feed: 'https://example.test/rss' },
    });

    const page = await podcastPage({ id: 'feed' });
    expect(page.episodes?.map(episode => episode.download_ref)).toEqual(['episode:allowed', undefined]);
    await leavePodcast('feed', page);
    expect(request).toHaveBeenLastCalledWith('/api/v1/commands/unsubscribe', expect.objectContaining({
      method: 'POST',
      body: { ref: 'show:opaque' },
      headers: { 'X-Soundsible-Contract': '1', 'Idempotency-Key': expect.stringMatching(/^[0-9a-f-]{36}$/) },
    }));
    expect(api.unsubscribePodcast).not.toHaveBeenCalled();
  });

  it('keeps the previous station API and never sends the Ref of a different subscription', async () => {
    await leavePodcast('older', null);
    await leavePodcast('current', {
      showRef: 'show:previous',
      subscription: { id: 'previous', title: 'Previous', rss_url: 'https://example.test/rss' },
    });
    expect(api.unsubscribePodcast).toHaveBeenNthCalledWith(1, 'older');
    expect(api.unsubscribePodcast).toHaveBeenNthCalledWith(2, 'current');
    expect(request).not.toHaveBeenCalled();
  });
});

describe('search stages', () => {
  beforeEach(() => {
    vi.resetAllMocks();
    forgetHandshake();
  });

  it('asks the station for either stage of a search', async () => {
    vi.mocked(request).mockResolvedValueOnce({ contract: { served: [1] } });
    await readHandshake();
    vi.mocked(request).mockResolvedValue({ title: 'a b', sections: [] });
    await searchPage('a b', undefined, 'quick');
    await searchPage('a b');
    expect(vi.mocked(request).mock.calls.slice(1).map(([path]) => path))
      .toEqual(['/api/v1/pages/search?q=a+b&stage=quick', '/api/v1/pages/search?q=a+b']);
  });

  it('asks a station without Pages through the previous API', async () => {
    vi.mocked(request).mockResolvedValueOnce({ contract: { served: [0] } });
    await readHandshake();
    const { signal } = new AbortController();
    await searchPage('a b', signal, 'quick');
    await searchPage('a b', signal);
    expect(vi.mocked(api.searchCatalog).mock.calls).toEqual([['a b', signal, 'quick'], ['a b', signal]]);
  });
});
