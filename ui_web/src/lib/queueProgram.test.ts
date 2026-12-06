import { describe, expect, it } from 'vitest';
import type { Track } from '../types/music';
import { createQueueEntry, type PlaybackContextDescriptor, type PlaybackQueueEntry } from './playbackQueue';
import {
  DEFAULT_NORMAL_POLICY,
  createRadioProgram,
  isAutoplayActive,
  legacyRadioProjection,
  policyFromWire,
  policyToWireContinuation,
} from './queueProgram';
import { projectNormalQueue } from './queueProjection';

const song = (id: string, over: Partial<Track> = {}): Track => ({
  id,
  title: `Title ${id}`,
  artist: 'Artist',
  duration: 180,
  ...over,
});

const album: PlaybackContextDescriptor = { id: 'album:1', kind: 'album', label: 'Album One' };
const library: PlaybackContextDescriptor = { id: 'library', kind: 'library', label: 'Library', destination: '/' };

const ctxEntry = (id: string, descriptor: PlaybackContextDescriptor = album, index = 0): PlaybackQueueEntry =>
  createQueueEntry(song(id), 'context', descriptor.kind, descriptor, index);
const manualEntry = (id: string): PlaybackQueueEntry =>
  createQueueEntry(song(id), 'manual', 'add_to_queue');
const radioEntry = (id: string): PlaybackQueueEntry =>
  createQueueEntry(song(id), 'generated', 'radio');
const autoplayEntry = (id: string): PlaybackQueueEntry =>
  createQueueEntry(song(id), 'generated', 'autoplay');

describe('NormalSessionPolicy and wire codecs', () => {
  it('resolves Autoplay strictly when Radio is inactive', () => {
    expect(isAutoplayActive(DEFAULT_NORMAL_POLICY, true)).toBe(true);
    expect(isAutoplayActive(DEFAULT_NORMAL_POLICY, false)).toBe(false);
    expect(isAutoplayActive({ radio: null, autoplay: true }, false)).toBe(true);
    expect(isAutoplayActive({ radio: null, autoplay: false }, true)).toBe(false);
    expect(isAutoplayActive({ radio: createRadioProgram(song('s1')), autoplay: true }, true)).toBe(false);
  });

  it('round-trips Radio and Autoplay overrides through the v1 wire format', () => {
    const seed = song('seed-1', { source: 'preview', youtube_id: 'yt123456789' });
    const radioPolicy = { radio: createRadioProgram(seed), autoplay: null };
    const cont = policyToWireContinuation(radioPolicy);
    expect(cont).toEqual({ kind: 'fixed', seed });
    expect(legacyRadioProjection(radioPolicy)).toEqual({ active: true, seedId: seed.id, seed });
    expect(policyFromWire(cont, legacyRadioProjection(radioPolicy))).toEqual(radioPolicy);

    const onPolicy = { radio: null, autoplay: true };
    expect(policyFromWire(policyToWireContinuation(onPolicy), legacyRadioProjection(onPolicy))).toEqual(onPolicy);

    const offPolicy = { radio: null, autoplay: false };
    expect(policyFromWire(policyToWireContinuation(offPolicy), legacyRadioProjection(offPolicy))).toEqual(offPolicy);

    expect(policyFromWire(null, legacyRadioProjection(DEFAULT_NORMAL_POLICY))).toEqual(DEFAULT_NORMAL_POLICY);
  });

  it('reads legacy radio payloads with seedId only and enforces bounded string lengths', () => {
    const queue = [song('known-1', { title: 'Known Track', artist: 'Band' })];
    expect(policyFromWire(undefined, { active: true, seedId: 'known-1' }, queue)).toEqual({
      radio: { seed: { id: 'known-1', title: 'Known Track', artist: 'Band', duration: 180 } },
      autoplay: null,
    });
    expect(policyFromWire(undefined, { active: true, seedId: 'aBcDeF12345' })).toEqual({
      radio: { seed: { id: 'aBcDeF12345', title: '', artist: '', source: 'preview' } },
      autoplay: null,
    });
    expect(policyFromWire({ kind: 'fixed', seed: { id: 'x', title: 't'.repeat(700), artist: 'a' } })).toEqual({
      radio: { seed: { id: 'x', title: 't'.repeat(512), artist: 'a' } },
      autoplay: null,
    });
  });
});

describe('projectNormalQueue collectives', () => {
  it('orders Requests, Collection, and Autoplay in playback order', () => {
    const current = ctxEntry('c0', album, 0);
    const req = manualEntry('m1');
    const c1 = ctxEntry('c1', album, 1);
    const a1 = autoplayEntry('a1');

    const collectives = projectNormalQueue({
      queue: [current, req, c1, a1],
      index: 0,
      repeat: 'off',
      policy: DEFAULT_NORMAL_POLICY,
      autoplayEnabled: true,
      planning: false,
    });

    expect(collectives.map((c) => c.kind)).toEqual(['requests', 'collection', 'autoplay']);
    expect(collectives[0]).toMatchObject({ kind: 'requests', entries: [req] });
    expect(collectives[1]).toMatchObject({ kind: 'collection', remaining: 1, expands: true, entries: [c1] });
    expect(collectives[2]).toMatchObject({ kind: 'autoplay', entries: [a1], planning: false });
  });

  it('never renders a collection or Autoplay when Radio is active, even with stale entries', () => {
    const seed = song('seed-1');
    const current = radioEntry('seed-1');
    const req = manualEntry('m1');
    const staleCtx = ctxEntry('c1', library, 1);
    const staleAuto = autoplayEntry('a1');
    const rad = radioEntry('r1');

    const collectives = projectNormalQueue({
      queue: [current, req, staleCtx, rad, staleAuto],
      index: 0,
      repeat: 'off',
      policy: { radio: createRadioProgram(seed), autoplay: null },
      autoplayEnabled: true,
      planning: false,
    });

    expect(collectives.map((c) => c.kind)).toEqual(['requests', 'radio']);
    expect(collectives[1]).toMatchObject({ kind: 'radio', seed, entries: [rad], planning: false });
  });

  it('keeps an active Radio collective visible while its first batch is planning', () => {
    const seed = song('seed-1');
    const collectives = projectNormalQueue({
      queue: [ctxEntry('seed-1')],
      index: 0,
      repeat: 'off',
      policy: { radio: createRadioProgram(seed), autoplay: null },
      autoplayEnabled: false,
      planning: true,
    });

    expect(collectives).toEqual([
      { kind: 'radio', id: 'radio', seed, entries: [], planning: true },
    ]);
  });

  it('shows Autoplay while planning or when tracks are lined up, and hides it when off or repeating', () => {
    const single = [ctxEntry('s1')];
    expect(projectNormalQueue({
      queue: single,
      index: 0,
      repeat: 'off',
      policy: { radio: null, autoplay: true },
      autoplayEnabled: false,
      planning: true,
    })).toEqual([{ kind: 'autoplay', id: 'autoplay', entries: [], planning: true }]);

    const withAuto = [ctxEntry('s1'), autoplayEntry('a1')];
    expect(projectNormalQueue({
      queue: withAuto,
      index: 0,
      repeat: 'off',
      policy: { radio: null, autoplay: false },
      autoplayEnabled: true,
      planning: false,
    })).toEqual([]);

    expect(projectNormalQueue({
      queue: withAuto,
      index: 0,
      repeat: 'all',
      policy: { radio: null, autoplay: true },
      autoplayEnabled: true,
      planning: false,
    })).toEqual([]);

    // Remote controller sees target autoplay tracks even when local autoplayEnabled is unknown/false.
    expect(projectNormalQueue({
      queue: withAuto,
      index: 0,
      repeat: 'off',
      policy: DEFAULT_NORMAL_POLICY,
      autoplayEnabled: false,
      planning: false,
    })).toEqual([{ kind: 'autoplay', id: 'autoplay', entries: [withAuto[1]], planning: false }]);
  });

  it('marks Library collections as non-expanding', () => {
    const c0 = ctxEntry('l0', library, 0);
    const c1 = ctxEntry('l1', library, 1);
    const collectives = projectNormalQueue({
      queue: [c0, c1],
      index: 0,
      repeat: 'off',
      policy: DEFAULT_NORMAL_POLICY,
      autoplayEnabled: false,
      planning: false,
    });
    expect(collectives).toHaveLength(1);
    expect(collectives[0]).toMatchObject({ kind: 'collection', expands: false, remaining: 1 });
  });
});
