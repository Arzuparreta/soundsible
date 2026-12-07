import { cleanup, fireEvent, render, screen, waitFor } from '@solidjs/testing-library';
import { afterEach, beforeEach, expect, it, vi } from 'vitest';

const mocks = vi.hoisted(() => ({
  request: vi.fn(),
  clear: vi.fn(),
  incoming: vi.fn(),
  dismiss: vi.fn(),
  addListener: vi.fn(),
  offlineCommand: vi.fn(),
}));
const account = { id: 'member', username: 'member', display_name: 'Member', role: 'member' };

vi.mock('../../lib/http', async original => ({ ...await original<typeof import('../../lib/http')>(), request: mocks.request }));
vi.mock('./engine', () => ({
  engine: { state: async () => ({ generation: 1, origin: 'https://music.example' }), clear: mocks.clear, deviceName: async () => ({ name: 'Phone' }) },
  useEngine: () => {}, watchEngine: async () => () => {},
}));
vi.mock('./share', async original => ({
  ...await original<typeof import('./share')>(),
  nativeShare: {
    incoming: mocks.incoming,
    dismiss: mocks.dismiss,
    addListener: mocks.addListener,
    open: vi.fn(),
  },
}));
vi.mock('./offline', async original => ({
  ...await original<typeof import('./offline')>(),
  offline: {
    command: mocks.offlineCommand,
    addListener: async () => ({ remove: async () => {} }),
  },
}));
vi.mock('./SharedPlayer', () => ({ default: (props: { leave: () => Promise<void> }) => <button onClick={() => void props.leave()}>Sign out</button> }));
// The account check stays running while the library read is pending.
vi.mock('../../stores/library', async original => ({ ...await original<typeof import('../../stores/library')>(), syncLibrary: () => new Promise<void>(() => {}) }));

import AndroidStart from './AndroidStart';

beforeEach(() => {
  vi.resetAllMocks();
  mocks.addListener.mockResolvedValue({ remove: async () => {} });
  mocks.incoming.mockResolvedValue({ incoming: null });
  mocks.dismiss.mockResolvedValue({ dismissed: true });
  mocks.offlineCommand.mockResolvedValue({ user: null, items: [], usedBytes: 0, limitBytes: 0, playlists: {} });
});

afterEach(cleanup);

it('signs out while the startup account check is still running', async () => {
  mocks.request.mockImplementation(async (path: string) => path === '/api/auth/state' ? { requires_login: true, user: account } : {});
  mocks.clear.mockResolvedValue({ generation: 2, origin: 'https://music.example' });
  render(() => <AndroidStart installation={{} as never} switchLibrary={async () => {}} />);
  fireEvent.click(await screen.findByRole('button', { name: 'Sign out' }));
  await waitFor(() => expect(mocks.clear).toHaveBeenCalledWith({ forget: false }));
  expect(mocks.request).toHaveBeenCalledWith('/api/auth/logout', expect.anything());
});

it('allows dismissing an incoming invitation while the startup account check is busy', async () => {
  mocks.request.mockImplementation(() => new Promise(() => {}));
  mocks.incoming.mockResolvedValue({
    incoming: { token: 'inv-1', url: 'https://invite.example/player/#/invite/isolated_invite_token' },
  });
  const view = render(() => <AndroidStart installation={{} as never} switchLibrary={async () => {}} />);
  await screen.findByTestId('android-incoming-invite');
  const connectBtn = view.container.querySelector<HTMLButtonElement>('[data-invite-connect]')!;
  const dismissBtn = view.container.querySelector<HTMLButtonElement>('[data-invite-dismiss]')!;
  expect(connectBtn.disabled).toBe(true);
  expect(dismissBtn.disabled).toBe(false);
  fireEvent.click(dismissBtn);
  await waitFor(() => expect(mocks.dismiss).toHaveBeenCalledExactlyOnceWith({ token: 'inv-1' }));
  await waitFor(() => expect(screen.queryByTestId('android-incoming-invite')).toBeNull());
});

it('does not show the unreachable banner on startup before the station check finishes when no offline copies exist', async () => {
  mocks.request.mockImplementation(() => new Promise(() => {}));
  render(() => <AndroidStart installation={{} as never} switchLibrary={async () => {}} />);
  await screen.findByText('Loading…');
  expect(screen.queryByText("Couldn't reach your station, so this may not be everything.")).toBeNull();
});
