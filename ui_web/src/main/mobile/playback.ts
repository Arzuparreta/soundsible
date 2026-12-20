import { registerPlugin, type PluginListenerHandle } from '@capacitor/core';
import type { ProgramState, ProgramCommand, ProgramTransport } from '../lib/program/runtime';

interface NativePlaybackPayload extends Omit<ProgramState, 'items' | 'queue'> {
  items?: ProgramState['items'];
  queue?: ProgramState['queue'];
  queueRevision?: number;
}

export interface NativePlaybackPlugin {
  state(): Promise<NativePlaybackPayload>;
  command(options: ProgramCommand & { generation: number }): Promise<NativePlaybackPayload>;
  addListener(event: 'playbackState', callback: (state: NativePlaybackPayload) => void): Promise<PluginListenerHandle>;
}
export const playback = registerPlugin<NativePlaybackPlugin>('SoundsiblePlayback');

export function createNativeTransport(plugin: NativePlaybackPlugin): ProgramTransport {
  let cachedQueue: { generation: number; queueToken: string; queueRevision?: number; items: ProgramState['items']; queue: ProgramState['queue'] } | null = null;

  function rememberQueue(payload: NativePlaybackPayload): ProgramState | null {
    if (Array.isArray(payload.items) && Array.isArray(payload.queue)) {
      cachedQueue = {
        generation: payload.generation,
        queueToken: payload.queueToken,
        queueRevision: payload.queueRevision,
        items: payload.items,
        queue: payload.queue,
      };
      return payload as ProgramState;
    }
    if (
      cachedQueue &&
      cachedQueue.generation === payload.generation &&
      cachedQueue.queueToken === payload.queueToken &&
      (payload.queueRevision === undefined || cachedQueue.queueRevision === undefined || cachedQueue.queueRevision === payload.queueRevision)
    ) {
      return { ...payload, items: cachedQueue.items, queue: cachedQueue.queue } as ProgramState;
    }
    return null;
  }

  return {
    state: async () => {
      const fresh = await plugin.state();
      return rememberQueue(fresh) ?? (fresh as ProgramState);
    },
    command: async command => {
      const fresh = await plugin.command(command);
      return rememberQueue(fresh) ?? (fresh as ProgramState);
    },
    listen: async callback => {
      const listener = await plugin.addListener('playbackState', payload => {
        const hydrated = rememberQueue(payload);
        if (hydrated) {
          callback(hydrated);
          return;
        }
        void plugin.state().then(fresh => {
          const full = rememberQueue(fresh) ?? (fresh as ProgramState);
          callback(full);
        }).catch(() => {});
      });
      return () => { void listener.remove(); };
    },
  };
}

export const nativeProgramTransport: ProgramTransport = createNativeTransport(playback);
export { mixedProgram } from '../lib/program/tracks';
