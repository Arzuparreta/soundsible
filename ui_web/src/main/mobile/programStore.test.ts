import { createRoot, createSignal } from 'solid-js';
import { describe, expect, it, vi } from 'vitest';
import { installHapticTransport } from '../../lib/haptics';
import { createNativeProgramStore } from './programStore';
import { state } from '../../stores/core';
import { contextContinuation } from '../../lib/playbackQueue';
import type { ProgramState } from '../lib/program/runtime';

const occurrence = (key: string, title: string) => ({ key, source: 'local' as const, id: key, title, artist: 'Artist' });

function program(items: ReturnType<typeof occurrence>[]): ProgramState {
  return {
    generation: 1, ready: true, items, index: 0, playing: false, playWhenReady: false, state: 3,
    positionMs: 0, durationMs: 0, shuffle: false, repeat: 0, queueToken: 'queue', programToken: 'program',
  } as unknown as ProgramState;
}

describe('a native programme the shared player did not start', () => {
  it('continues its context in the queue, as the web does', () => {
    const dispose = createRoot(dispose => {
      const [current] = createSignal<ProgramState | null>(program([occurrence('a', 'First'), occurrence('b', 'Second'), occurrence('c', 'Third')]));
      createNativeProgramStore({ program: current, execute: vi.fn(), available: (tracks, index) => ({ tracks, index }) });
      return dispose;
    });
    const continuation = contextContinuation(state.playback.queue, state.playback.index, false);
    expect(continuation?.remaining).toBe(2);
    expect(continuation?.next.title).toBe('Second');
    dispose();
  });

  it('gives the playing stream the length Media3 measured and an unverified match, for its lyrics', () => {
    const dispose = createRoot(dispose => {
      const stream = { key: 's', source: 'preview' as const, id: 'B1111111111', title: 'Stream', artist: 'Artist' };
      const [current] = createSignal<ProgramState | null>({ ...program([]), items: [stream], durationMs: 600000 } as unknown as ProgramState);
      createNativeProgramStore({ program: current, execute: vi.fn(), available: (tracks, index) => ({ tracks, index }) });
      return dispose;
    });
    expect(state.playback.currentTrack?.duration).toBe(600);
    expect(state.playback.currentTrack?.playback_source_kind).toBe('unverified');
    dispose();
  });

  it('pulses on the transport presses the web pulses on', () => {
    const pulse = vi.fn();
    const uninstall = installHapticTransport(pulse);
    const execute = vi.fn().mockResolvedValue(undefined);
    let controller!: ReturnType<typeof createNativeProgramStore>;
    const dispose = createRoot(dispose => {
      const [current] = createSignal<ProgramState | null>(program([occurrence('a', 'First')]));
      controller = createNativeProgramStore({ program: current, execute, available: (tracks, index) => ({ tracks, index }) });
      return dispose;
    });
    controller.togglePlay(); controller.pausePlayback(); controller.resumePlayback();
    expect(pulse).toHaveBeenCalledTimes(3);
    expect(execute.mock.calls.map(([command]) => command.action)).toEqual(['play', 'pause', 'play']);
    uninstall(); dispose();
  });

  it('marks the cued DJ handoff the service has loaded, as the web marks its armed mix', () => {
    const [current, setCurrent] = createSignal<ProgramState | null>(null);
    const dispose = createRoot(dispose => {
      createNativeProgramStore({ program: current, execute: vi.fn(), available: (tracks, index) => ({ tracks, index }) });
      return dispose;
    });
    const dj = (editableFrom: number) => ({ ...program([occurrence('a', 'Now'), occurrence('b', 'Next')]), dj: { active: true, phase: 'ready', editableFrom } }) as unknown as ProgramState;
    setCurrent(dj(1));
    expect(state.autoMode.transition.status).toBe('idle');
    setCurrent(dj(2));
    expect(state.autoMode.transition.status).toBe('armed');
    setCurrent(null);
    expect(state.autoMode.transition.status).toBe('idle');
    dispose();
  });

  it('stores a new queue when its entries change, as the player\'s queue views compare the array', () => {
    const [current, setCurrent] = createSignal<ProgramState | null>(program([occurrence('a', 'First'), occurrence('b', 'Request')]));
    const dispose = createRoot(dispose => {
      createNativeProgramStore({ program: current, execute: vi.fn(), available: (tracks, index) => ({ tracks, index }) });
      return dispose;
    });
    const before = state.playback.queue;
    setCurrent({ ...program([occurrence('a', 'First')]), positionMs: 1000 } as unknown as ProgramState);
    const after = state.playback.queue;
    expect(after).not.toBe(before);
    expect(after.map(entry => entry.queueId)).toEqual(['a']);
    setCurrent({ ...program([occurrence('a', 'First')]), positionMs: 2000 } as unknown as ProgramState);
    expect(state.playback.queue).toBe(after);
    dispose();
  });

  it('keeps preview cover URLs on currentTrack and queue entries', () => {
    const dispose = createRoot(dispose => {
      const preview = {
        key: 'p1', source: 'preview' as const, id: 'B1111111111',
        title: 'Preview', artist: 'Artist',
        cover: 'https://i.ytimg.com/vi/B1111111111/hqdefault.jpg',
      };
      const [current] = createSignal<ProgramState | null>({ ...program([]), items: [preview] } as unknown as ProgramState);
      createNativeProgramStore({ program: current, execute: vi.fn(), available: (tracks, index) => ({ tracks, index }) });
      return dispose;
    });
    expect(state.playback.currentTrack?.cover).toBe('https://i.ytimg.com/vi/B1111111111/hqdefault.jpg');
    expect(state.playback.queue[0]?.cover).toBe('https://i.ytimg.com/vi/B1111111111/hqdefault.jpg');
    dispose();
  });

  it('updates currentTrack title, artist and cover without retaining omitted fields from the previous track', () => {
    const [current, setCurrent] = createSignal<ProgramState | null>(null);
    const dispose = createRoot(dispose => {
      createNativeProgramStore({ program: current, execute: vi.fn(), available: (tracks, index) => ({ tracks, index }) });
      return dispose;
    });
    const first = { key: 'k1', source: 'preview' as const, id: 'B1111111111', title: 'Track One', artist: 'Artist One', album: 'Album One', cover: 'https://img.example/1.jpg' };
    const second = { key: 'k2', source: 'local' as const, id: 'local-2', title: 'Track Two', artist: 'Artist Two' };
    setCurrent({ ...program([]), items: [first, second], index: 0, id: first.id, title: first.title, artist: first.artist } as unknown as ProgramState);
    expect(state.playback.currentTrack?.title).toBe('Track One');
    expect(state.playback.currentTrack?.artist).toBe('Artist One');
    expect(state.playback.currentTrack?.album).toBe('Album One');
    expect(state.playback.currentTrack?.cover).toBe('https://img.example/1.jpg');

    setCurrent({ ...program([]), items: [first, second], index: 1, id: second.id, title: second.title, artist: second.artist } as unknown as ProgramState);
    expect(state.playback.currentTrack?.id).toBe('local-2');
    expect(state.playback.currentTrack?.title).toBe('Track Two');
    expect(state.playback.currentTrack?.artist).toBe('Artist Two');
    expect(state.playback.currentTrack?.cover).toBeUndefined();
    expect(state.playback.currentTrack?.album).toBeUndefined();
    expect(state.playback.currentTrack?.playback_source_kind).toBeUndefined();

    // In-place update at the same index clears/replaces changed metadata immediately.
    const updatedSecond = { key: 'k2', source: 'preview' as const, id: 'C2222222222', title: 'Track Two', artist: 'Updated Artist Two', cover: 'https://img.example/2-new.jpg' };
    setCurrent({ ...program([]), items: [first, updatedSecond], index: 1, id: updatedSecond.id, title: updatedSecond.title, artist: updatedSecond.artist } as unknown as ProgramState);
    expect(state.playback.currentTrack?.artist).toBe('Updated Artist Two');
    expect(state.playback.currentTrack?.cover).toBe('https://img.example/2-new.jpg');
    dispose();
  });

  it('switches the UI to DJ mode immediately without waiting for native planning to finish', async () => {
    const [current, setCurrent] = createSignal<ProgramState | null>(program([occurrence('a', 'First')]));
    let resolveCommand!: () => void;
    const execute = vi.fn(() => new Promise<void>(resolve => { resolveCommand = resolve; }));
    let controller!: ReturnType<typeof createNativeProgramStore>;
    const dispose = createRoot(dispose => {
      controller = createNativeProgramStore({ program: current, execute, available: (tracks, index) => ({ tracks, index }) });
      return dispose;
    });

    expect(state.autoMode.active).toBe(false);
    controller.enterAutoMode();
    expect(state.autoMode.active).toBe(true);
    expect(state.autoMode.phase).toBe('planning');

    // A periodic ticker snapshot arriving before the native command commits must not flicker back to Normal.
    setCurrent({ ...program([occurrence('a', 'First')]), positionMs: 500, dj: { active: false, phase: 'idle' } } as unknown as ProgramState);
    expect(state.autoMode.active).toBe(true);

    resolveCommand();
    await Promise.resolve();
    setCurrent({ ...program([occurrence('a', 'First')]), dj: { active: true, phase: 'planning' } } as unknown as ProgramState);
    expect(state.autoMode.active).toBe(true);
    expect(state.autoMode.phase).toBe('planning');

    setCurrent({ ...program([occurrence('a', 'First')]), dj: { active: true, phase: 'warming' } } as unknown as ProgramState);
    expect(state.autoMode.active).toBe(true);
    expect(state.autoMode.phase).toBe('warming');

    controller.exitAutoMode();
    expect(state.autoMode.active).toBe(false);
    expect(state.autoMode.phase).toBe('idle');
    resolveCommand();
    await Promise.resolve();
    dispose();
  });

  it('reverts optimistic DJ mode switch if the native command rejects', async () => {
    const [current] = createSignal<ProgramState | null>(program([occurrence('a', 'First')]));
    const execute = vi.fn().mockRejectedValue(new Error('denied'));
    let controller!: ReturnType<typeof createNativeProgramStore>;
    const dispose = createRoot(dispose => {
      controller = createNativeProgramStore({ program: current, execute, available: (tracks, index) => ({ tracks, index }) });
      return dispose;
    });

    controller.enterAutoMode();
    expect(state.autoMode.active).toBe(true);
    await Promise.resolve();
    await Promise.resolve();
    expect(state.autoMode.active).toBe(false);
    expect(state.autoMode.phase).toBe('idle');
    dispose();
  });
});
