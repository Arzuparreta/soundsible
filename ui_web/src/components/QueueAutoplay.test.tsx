import { render, fireEvent, screen } from '@solidjs/testing-library';
import { createSignal } from 'solid-js';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import type { RadioProgram } from '../lib/queueProgram';
import type { Track } from '../types/music';

const setSessionAutoplay = vi.fn();
const [mockRemote, setMockRemote] = createSignal(false);
const [mockAutoplayFeature, setMockAutoplayFeature] = createSignal(true);
const [mockTrack, setMockTrack] = createSignal<Track | null>({ id: 'song-1', title: 'Song', artist: 'Artist' });
const [mockRadio, setMockRadio] = createSignal<RadioProgram | null>(null);
const [mockAutoplayEnabled, setMockAutoplayEnabled] = createSignal(false);
const [mockAutoplayOverride, setMockAutoplayOverride] = createSignal<boolean | null>(null);
const [mockPlanning, setMockPlanning] = createSignal(false);

vi.mock('../lib/i18n', () => ({
  t: (key: string, params?: Record<string, string>) => (params ? `${key}:${JSON.stringify(params)}` : key),
}));

vi.mock('../lib/playerPlatform', () => ({
  hasPlayerFeature: (feature: string) => (feature === 'autoplay' ? mockAutoplayFeature() : true),
}));

vi.mock('../stores/player', () => ({
  player: () => ({
    remote: mockRemote(),
    playback: {
      currentTrack: mockTrack(),
      radio: mockRadio(),
      autoplayEnabled: mockAutoplayEnabled(),
      autoplayOverride: mockAutoplayOverride(),
      continuationPlanning: mockPlanning(),
      queue: [],
      index: 0,
    },
    actions: {
      setSessionAutoplay,
    },
  }),
}));

import { QueueAutoplay } from './QueueAutoplay';

describe('QueueAutoplay', () => {
  beforeEach(() => {
    setSessionAutoplay.mockReset();
    setMockRemote(false);
    setMockAutoplayFeature(true);
    setMockTrack({ id: 'song-1', title: 'Song', artist: 'Artist' });
    setMockRadio(null);
    setMockAutoplayEnabled(false);
    setMockAutoplayOverride(null);
    setMockPlanning(false);
  });

  it('acts as a direct binary toggle button for session Autoplay', () => {
    const { unmount } = render(() => <QueueAutoplay />);
    const button = screen.getByRole('button');
    expect(button).toHaveAttribute('data-queue-autoplay');
    expect(button).toHaveAttribute('aria-pressed', 'false');
    expect(button).toHaveAccessibleName('nowPlaying.autoplayStatus:{"value":"nowPlaying.autoplayOff"}');

    fireEvent.click(button);
    expect(setSessionAutoplay).toHaveBeenCalledWith(true);

    setMockAutoplayOverride(true);
    expect(button).toHaveAttribute('aria-pressed', 'true');
    expect(button).toHaveAttribute('data-enabled');
    expect(button).toHaveAccessibleName('nowPlaying.autoplayStatus:{"value":"nowPlaying.autoplayOn"}');

    fireEvent.click(button);
    expect(setSessionAutoplay).toHaveBeenCalledWith(false);
    unmount();
  });

  it('hides when Radio is active, during podcasts, on remote targets, or without autoplay support', () => {
    const { container, unmount } = render(() => <QueueAutoplay />);
    expect(container.querySelector('[data-queue-autoplay]')).toBeInTheDocument();

    setMockRadio({ seed: { id: 'song-1', title: 'Song', artist: 'Artist' }, profile: 'balanced' });
    expect(container.querySelector('[data-queue-autoplay]')).toBeNull();
    setMockRadio(null);

    setMockTrack({ id: 'ep-1', title: 'Ep', artist: 'Show', media_kind: 'podcast_episode' });
    expect(container.querySelector('[data-queue-autoplay]')).toBeNull();
    setMockTrack({ id: 'song-1', title: 'Song', artist: 'Artist' });

    setMockRemote(true);
    expect(container.querySelector('[data-queue-autoplay]')).toBeNull();
    setMockRemote(false);

    setMockAutoplayFeature(false);
    expect(container.querySelector('[data-queue-autoplay]')).toBeNull();
    unmount();
  });

  it('reflects planning progress with aria-busy', () => {
    setMockAutoplayEnabled(true);
    setMockPlanning(true);
    const { unmount } = render(() => <QueueAutoplay />);
    const button = screen.getByRole('button');
    expect(button).toHaveAttribute('aria-busy', 'true');
    unmount();
  });
});
