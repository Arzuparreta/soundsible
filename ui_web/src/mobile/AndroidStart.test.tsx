import { cleanup, fireEvent, render, screen, waitFor } from '@solidjs/testing-library';
import { afterEach, expect, it, vi } from 'vitest';

const mocks = vi.hoisted(() => ({ request: vi.fn(), clear: vi.fn() }));
const account = { id: 'member', username: 'member', display_name: 'Member', role: 'member' };

vi.mock('../lib/http', async original => ({ ...await original<typeof import('../lib/http')>(), request: mocks.request }));
vi.mock('./engine', () => ({
  engine: { state: async () => ({ generation: 1, origin: 'https://music.example' }), clear: mocks.clear, deviceName: async () => ({ name: 'Phone' }) },
  useEngine: () => {}, watchEngine: async () => () => {},
}));
vi.mock('./SharedPlayer', () => ({ default: (props: { leave: () => Promise<void> }) => <button onClick={() => void props.leave()}>Sign out</button> }));
// The account check stays running while the library read is pending.
vi.mock('../stores/library', async original => ({ ...await original<typeof import('../stores/library')>(), syncLibrary: () => new Promise<void>(() => {}) }));

import AndroidStart from './AndroidStart';

afterEach(cleanup);

it('signs out while the startup account check is still running', async () => {
  mocks.request.mockImplementation(async (path: string) => path === '/api/auth/state' ? { requires_login: true, user: account } : {});
  mocks.clear.mockResolvedValue({ generation: 2, origin: 'https://music.example' });
  render(() => <AndroidStart appearance={{} as never} feedback={{} as never} switchLibrary={async () => {}} />);
  fireEvent.click(await screen.findByRole('button', { name: 'Sign out' }));
  await waitFor(() => expect(mocks.clear).toHaveBeenCalledWith({ forget: false }));
  expect(mocks.request).toHaveBeenCalledWith('/api/auth/logout', expect.anything());
});
