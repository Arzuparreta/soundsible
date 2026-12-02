import { fireEvent, render, screen, waitFor } from '@solidjs/testing-library';
import { expect, it, vi } from 'vitest';
import AndroidRoot from './AndroidRoot';

const bridge = vi.hoisted(() => ({ select: vi.fn(), state: async () => ({}), lifecycle: [] as string[] }));
vi.mock('@capacitor/core', () => ({ registerPlugin: () => bridge }));
vi.mock('./back', () => ({ attachNativeBack: () => () => {} }));
vi.mock('./engine', () => ({ disableEngine: () => {} }));
vi.mock('./playback', () => ({ playback: { state: async () => ({ items: [] }) } }));
vi.mock('./live', () => ({ nativeLive: { liveState: async () => ({}) } }));
vi.mock('./AndroidStart', async () => {
  const { onCleanup } = await import('solid-js');
  return { default: (props: { switchLibrary(): Promise<void> }) => {
    bridge.lifecycle.push('station opened');
    onCleanup(() => bridge.lifecycle.push('station closed'));
    return <button onClick={props.switchLibrary}>Open phone library</button>;
  } };
});
vi.mock('./DevicePlayer', async () => {
  const { onCleanup } = await import('solid-js');
  return { default: (props: { generation: number; switchLibrary(): Promise<void> }) => {
    bridge.lifecycle.push(`phone opened ${props.generation}`);
    onCleanup(() => bridge.lifecycle.push('phone closed'));
    return <button onClick={props.switchLibrary}>Open station library</button>;
  } };
});

it('keeps the active shell until the native mode is ready and disposes it before mounting the other', async () => {
  let selected!: () => void;
  bridge.select.mockImplementationOnce(() => new Promise(resolve => {
    selected = () => resolve({ mode: 'device', generation: 4 });
  })).mockResolvedValueOnce({ mode: 'station', generation: 5 });

  render(() => <AndroidRoot initial={{ mode: 'station', generation: 3 }}
    installation={{} as never} />);
  const station = await screen.findByRole('button', { name: 'Open phone library' });
  fireEvent.click(station);
  expect(bridge.lifecycle).toEqual(['station opened']);
  await waitFor(() => expect(bridge.select).toHaveBeenCalledWith({ mode: 'device' }));
  selected();

  fireEvent.click(await screen.findByRole('button', { name: 'Open station library' }));
  await screen.findByRole('button', { name: 'Open phone library' });
  expect(bridge.lifecycle).toEqual([
    'station opened', 'station closed', 'phone opened 4', 'phone closed', 'station opened',
  ]);
});
