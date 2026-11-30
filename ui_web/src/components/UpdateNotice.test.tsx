import { fireEvent, render, screen, waitFor } from '@solidjs/testing-library';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { setLocale } from '../lib/i18n';
import { isNewerRelease, UpdateNotice, type UpdateStatus } from './UpdateNotice';

const { requestMock } = vi.hoisted(() => ({ requestMock: vi.fn() }));
vi.mock('../lib/http', () => ({ request: requestMock }));

function status(extra: Partial<UpdateStatus> = {}): UpdateStatus {
  return {
    current: '0.43.0', latest: '0.44.0', notes_url: 'https://example.invalid/v0.44.0',
    available: true, can_apply: true, reason: null, error: null,
    guide: 'https://example.invalid/INSTALL.md#9-updating', checking: false, ...extra,
  };
}

describe('isNewerRelease', () => {
  it('compares releases by their numbers', () => {
    expect(isNewerRelease('0.44.0', '0.43.0')).toBe(true);
    expect(isNewerRelease('0.43.10', '0.43.9')).toBe(true);
    expect(isNewerRelease('0.43.0', '0.43.0')).toBe(false);
    expect(isNewerRelease('1.0.0', '0.99.0')).toBe(true);
  });

  it('never offers or replaces a build that is not a release', () => {
    expect(isNewerRelease('0.44.0-rc.1', '0.43.0')).toBe(false);
    expect(isNewerRelease('0.44.0', 'edge')).toBe(false);
  });
});

describe('UpdateNotice', () => {
  beforeEach(async () => {
    await setLocale('en');
    requestMock.mockReset();
  });
  afterEach(() => vi.useRealTimers());

  it('shows nothing when no newer release exists', async () => {
    requestMock.mockResolvedValue(status({ latest: '0.43.0', available: false, can_apply: false }));
    const { container } = render(() => <UpdateNotice admin={true} />);
    await waitFor(() => expect(requestMock).toHaveBeenCalled());
    expect(container.textContent).toBe('');
  });

  it('keeps the station update from accounts that cannot install it', async () => {
    requestMock.mockResolvedValue(status());
    const { container } = render(() => <UpdateNotice admin={false} />);
    await waitFor(() => expect(requestMock).toHaveBeenCalled());
    expect(container.textContent).toBe('');
  });

  it('installs the release and reloads once the new version answers', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true });
    const reload = vi.fn();
    vi.stubGlobal('location', { ...window.location, reload });
    requestMock.mockImplementation(async (_path: string, opts: { method?: string } = {}) => {
      if (opts.method === 'POST') return { status: 'restarting', version: '0.44.0' };
      return requestMock.mock.calls.length > 2 ? status({ current: '0.44.0', available: false }) : status();
    });
    render(() => <UpdateNotice admin={true} />);
    fireEvent.click(await screen.findByText('Download and restart'));
    await screen.findByText('Updating and restarting…');
    expect(requestMock).toHaveBeenCalledWith('/api/updates/apply', expect.objectContaining({ method: 'POST' }));
    await vi.advanceTimersByTimeAsync(3000);
    await waitFor(() => expect(reload).toHaveBeenCalled());
    vi.unstubAllGlobals();
  });

  it('points an installation that cannot update itself to the manual steps', async () => {
    requestMock.mockResolvedValue(status({ can_apply: false, reason: 'modified' }));
    render(() => <UpdateNotice admin={true} />);
    expect(await screen.findByText('Soundsible 0.44.0 is available')).toBeTruthy();
    expect(screen.getByText('This checkout has local changes, so it is updated by hand.')).toBeTruthy();
    expect(screen.getByText('How to update').closest('a')?.getAttribute('href')).toBe('https://example.invalid/INSTALL.md#9-updating');
    expect(screen.queryByText('Download and restart')).toBeNull();
  });

  it('links a container to the Docker steps the engine names', async () => {
    const guide = 'https://example.invalid/DOCKER.md#update-or-restart-soundsible';
    requestMock.mockResolvedValue(status({ can_apply: false, reason: 'unsupported', guide }));
    render(() => <UpdateNotice admin={true} />);
    expect((await screen.findByText('How to update')).closest('a')?.getAttribute('href')).toBe(guide);
  });

  it('asks again while the engine is still checking, and stops when it is done', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true });
    requestMock
      .mockResolvedValueOnce(status({ latest: null, available: false, can_apply: false, checking: true }))
      .mockResolvedValue(status());
    render(() => <UpdateNotice admin={true} />);
    await waitFor(() => expect(requestMock).toHaveBeenCalledTimes(1));
    await vi.advanceTimersByTimeAsync(3000);
    expect(await screen.findByText('Soundsible 0.44.0 is available')).toBeTruthy();
    await vi.advanceTimersByTimeAsync(9000);
    expect(requestMock).toHaveBeenCalledTimes(2);
  });

  it('says when the last update failed', async () => {
    requestMock.mockResolvedValue(status({ error: { version: '0.44.0', message: 'npm ci failed' } }));
    render(() => <UpdateNotice admin={true} />);
    expect(await screen.findByText('Updating to 0.44.0 failed. The previous version is still running.')).toBeTruthy();
  });

  it('tells a native app about its own newer release', async () => {
    requestMock.mockResolvedValue(status({ current: '0.44.0', available: false, can_apply: false }));
    render(() => <UpdateNotice admin={false} appVersion="0.43.0" />);
    expect(await screen.findByText('This app 0.44.0 is available')).toBeTruthy();
    expect(screen.getByText("What's new").closest('a')?.getAttribute('href')).toBe('https://example.invalid/v0.44.0');
  });
});
