import { cleanup, fireEvent, render, screen, waitFor } from '@solidjs/testing-library';
import { afterEach, expect, it, vi } from 'vitest';
import { createSignal } from 'solid-js';
import { NativeLive } from './Live';
import { InShell } from '../../shell/AppBar.harness';
const mocked = vi.hoisted(() => ({ state: vi.fn(), command: vi.fn(), listen: vi.fn(), directory: vi.fn(), share: vi.fn() }));
vi.mock('./live', () => ({ nativeLive: { liveState: mocked.state, liveCommand: mocked.command, addListener: mocked.listen, liveDirectory: mocked.directory } }));
vi.mock('./share', () => ({ nativeShareLive: mocked.share }));
vi.mock('../../lib/i18n', async importOriginal => {
  const actual = await importOriginal<typeof import('../../lib/i18n')>();
  const t = (key: string, params?: { name: string }) => key === 'live.defaultTitle' ? `Session by ${params?.name}` : key;
  return { ...actual, t, tr: t };
});
vi.mock('../../lib/shellLayout', async importOriginal => ({
  ...await importOriginal<typeof import('../../lib/shellLayout')>(),
  desktopShell: () => false,
}));
const session = { id: 'room', title: 'Room', host: { display_name: 'DJ' }, listener_count: 1, whep_url: 'https://media.example/live/whep' };
function renderLive(props: Parameters<typeof NativeLive>[0]) {
  return render(() => <InShell><NativeLive {...props} /></InShell>);
}
afterEach(() => { cleanup(); vi.restoreAllMocks(); vi.unstubAllGlobals(); vi.clearAllMocks(); });
function setup() {
  const remove = vi.fn().mockResolvedValue(undefined);
  let update: ((state: unknown) => void) | undefined;
  mocked.listen.mockImplementation((_event, callback) => { update = callback; return Promise.resolve({ remove }); });
  mocked.state.mockResolvedValue({ generation: 4, ready: true, host: null, listener: null });
  mocked.directory.mockResolvedValue({ config: { state: 'available', api_url: 'https://community.example' }, sessions: [session] });
  vi.stubGlobal('fetch', vi.fn().mockResolvedValue(new Response(JSON.stringify({ sessions: [session] }), { status: 200 })));
  return { remove, update: (state: unknown) => update?.(state) };
}
it('uses the native service for hosting, preserves room on view cleanup and rejects stale events', async () => {
  const controls = setup();
  mocked.command.mockResolvedValue({ generation: 4, ready: true, host: { session, connected: true, messages: [] }, listener: null });
  const view = renderLive({ generation: () => 4, current: () => true, username: 'member' });
  await waitFor(() => expect(screen.getByRole('button', { name: 'live.goLive' })).toBeEnabled());
  await fireEvent.click(screen.getByRole('button', { name: 'live.goLive' }));
  expect(mocked.command).toHaveBeenCalledWith({ action: 'liveStart', title: 'Session by member', generation: 4 });
  expect(screen.getByRole('button', { name: 'live.end' })).toBeEnabled();
  controls.update({ generation: 3, ready: true, host: null, listener: null });
  expect(screen.getByRole('button', { name: 'live.end' })).toBeInTheDocument();
  view.unmount(); expect(controls.remove).toHaveBeenCalledOnce(); expect(mocked.command).toHaveBeenCalledOnce();
});
it('listens from the configured public directory and sends bounded room commands through native transport', async () => {
  const controls = setup();
  mocked.command.mockResolvedValue({ generation: 4, ready: true, host: null, listener: { session, playing: true, connected: true, volume: .8, messages: [] } });
  renderLive({ generation: () => 4, current: () => true, username: 'member' });
  await waitFor(() => expect(screen.getByRole('button', { name: /Room/ })).toBeEnabled());
  await fireEvent.click(screen.getByRole('button', { name: /Room/ }));
  expect(mocked.directory).toHaveBeenCalledWith({ generation: 4 });
  expect(fetch).not.toHaveBeenCalled();
  expect(mocked.command).toHaveBeenCalledWith({ action: 'liveListen', generation: 4, session: { ...session, api_url: 'https://community.example', guest_name: 'member' } });
  await fireEvent.click(screen.getByRole('button', { name: 'common.pause' }));
  expect(mocked.command).toHaveBeenLastCalledWith({ action: 'livePause', generation: 4 });
  await waitFor(() => expect(screen.getByRole('button', { name: 'common.back' })).toBeEnabled());
  await fireEvent.click(screen.getByRole('button', { name: 'common.back' }));
  expect(mocked.command).toHaveBeenLastCalledWith({ action: 'liveLeave', generation: 4 });
  controls.update({ generation: 4, ready: true, host: null, listener: null });
});
it('does not dispatch actions after account ownership changes', async () => {
  setup(); const [current, setCurrent] = createSignal(true);
  renderLive({ generation: () => 4, current, username: 'member' });
  await waitFor(() => expect(screen.getByRole('button', { name: 'live.goLive' })).toBeEnabled());
  setCurrent(false);
  await fireEvent.click(screen.getByRole('button', { name: 'live.goLive' }));
  expect(mocked.command).not.toHaveBeenCalled();
});
it('hands observed authentication expiry back to the account owner', async () => {
  setup(); const expired = vi.fn();
  mocked.command.mockRejectedValue({ code: 'AUTH_EXPIRED' });
  renderLive({ generation: () => 4, current: () => true, username: 'member', onAuthExpired: expired });
  await waitFor(() => expect(screen.getByRole('button', { name: 'live.goLive' })).toBeEnabled());
  await fireEvent.click(screen.getByRole('button', { name: 'live.goLive' }));
  await waitFor(() => expect(expired).toHaveBeenCalledOnce());
});

it('shows both programme decks and blend progress, rejects foreign artwork and shares only the public room', async () => {
  const controls = setup(); mocked.share.mockResolvedValue(true);
  const room = { ...session, id: 'isolated-room-123' };
  renderLive({ generation: () => 4, current: () => true, username: 'member' });
  await waitFor(() => expect(screen.getByRole('button', { name: /Room/ })).toBeEnabled());
  controls.update({ generation: 4, ready: true, host: null, listener: { session: room, connected: true, playing: true, messages: [], program: {
    transport: 'playing', primary: { title: 'Outgoing', artist: 'First artist', artwork_url: `https://community.example/v1/artwork/${room.id}/one.jpg` },
    secondary: { title: 'Incoming', artist: 'Second artist', artwork_url: `https://foreign.example/v1/artwork/${room.id}/two.jpg` },
    transition: { technique: 'long_blend', progress: .4 },
  } } });
  expect(screen.getByText('Outgoing')).toBeInTheDocument(); expect(screen.getByText('Incoming')).toBeInTheDocument();
  expect(screen.getByRole('progressbar', { name: 'long blend' })).toHaveAttribute('aria-valuenow', '40');
  expect(document.querySelectorAll('[data-live-listener] img')).toHaveLength(1);
  await fireEvent.click(screen.getByRole('button', { name: 'live.share' }));
  expect(mocked.share).toHaveBeenCalledWith(room, expect.any(Function), expect.any(Function));
});
