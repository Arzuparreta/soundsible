import { createEffect, createMemo, createSignal, onCleanup } from 'solid-js';
import { THEME_COLORS } from '../boot/themes';
import { playbackPalette, sampleArtwork } from '../lib/artworkPalette';
import { effectiveAccentSource, previewingCustomColors, staticAppearance } from '../lib/colorPreferences';
import { pageVisible } from '../lib/pageVisibility';
import { currentStageArt, loadStageImage, stageArtworkScope } from '../lib/stageBackdrop';
import { state } from '../stores/core';
import { player } from '../stores/player';

const CACHE_SIZE = 48;

/** One owner for artwork accents across the shell, including body-level portals. */
export default function PlaybackAppearance() {
  const root = document.documentElement;
  const firstScheme = root.dataset.theme === 'light' ? 'light' : 'dark';
  const firstColor = root.style.getPropertyValue('--custom-bg-base') || THEME_COLORS[firstScheme];
  const canvas = () => staticAppearance() ?? { scheme: firstScheme, color: firstColor };
  const forced = window.matchMedia?.('(forced-colors: active)');
  const [forcedColors, setForcedColors] = createSignal(forced?.matches ?? false);
  const forcedChanged = () => setForcedColors(forced!.matches);
  forced?.addEventListener('change', forcedChanged);

  const samples = new Map<string, string | null>();
  const [sample, setSample] = createSignal<string | null>(null);
  const scope = createMemo(stageArtworkScope);
  const trackId = createMemo(() => player().playback.currentTrack?.id);
  const src = createMemo(currentStageArt);
  const artworkKey = createMemo(() => {
    if (!src()) return '';
    if (!URL.canParse(src(), window.location.href)) return '';
    const url = new URL(src(), window.location.href);
    const isEngineCover = url.origin === window.location.origin && url.pathname.includes('/api/static/cover/');
    const revision = isEngineCover ? url.searchParams.get('rev') : null;
    if (revision?.startsWith('none-')) return '';
    // The engine versions SHA-256 artwork with a per-track revision.
    // Equal bytes can keep their sample across tracks with different counters.
    const hash = /^([a-f0-9]{64})-\d+$/.exec(revision ?? '')?.[1];
    const identity = hash ? [url.origin, url.searchParams.get('scope'), hash] : src();
    return JSON.stringify([scope(), identity]);
  });

  // Preload the same thumbnail the sidebar and full player already share.
  // Source changes and the compact player can use this promise without a
  // second image element or a different request mode.
  const image = createMemo(() => {
    scope();
    return src() && pageVisible() ? loadStageImage(src()) : undefined;
  });
  const active = createMemo((previous?: { scope: string; track: string }) => {
    const view = player();
    const id = trackId();
    if (!id || view.unreachable) return undefined;
    const phase = view.playback.phase;
    if (phase === 'playing') {
      return previous?.scope === scope() && previous.track === id ? previous : { scope: scope(), track: id };
    }
    if ((phase === 'buffering' || phase === 'recovering' || phase === 'loading') &&
        previous?.scope === scope() && previous.track === id) return previous;
    return undefined;
  });
  const allowed = createMemo(() => effectiveAccentSource(state.theme) === 'artwork' &&
    !previewingCustomColors() && !state.highContrast && !forcedColors());
  createEffect(() => {
    const key = artworkKey();
    if (!allowed() || !active() || !key) { setSample(null); return; }
    if (samples.has(key)) {
      const cached = samples.get(key)!;
      samples.delete(key);
      samples.set(key, cached);
      setSample(cached);
      return;
    }
    setSample(null);
    const promise = image();
    if (!promise) return;
    let cancelled = false;
    onCleanup(() => { cancelled = true; });
    void promise.then(loaded => {
      if (cancelled || !loaded || !pageVisible()) return;
      const color = sampleArtwork(loaded);
      if (samples.size >= CACHE_SIZE) samples.delete(samples.keys().next().value!);
      samples.set(key, color);
      setSample(color);
    });
  });

  const published = new Map<string, string>();
  createEffect(() => {
    const { scheme, color } = canvas();
    const dark = scheme === 'dark';
    const cover = allowed() ? sample() : null;
    const neutral = allowed() && state.theme === 'custom';
    const palette = cover || neutral
      ? playbackPalette(cover ?? (dark ? '#bcbfc6' : '#41454d'), dark, color)
      : null;
    for (const [name, value] of Object.entries(palette ?? {})) {
      if (published.get(name) === value) continue;
      root.style.setProperty(`--artwork-${name}`, value);
      published.set(name, value);
    }
    if (!palette) {
      for (const name of published.keys()) root.style.removeProperty(`--artwork-${name}`);
      published.clear();
    }
    root.toggleAttribute('data-artwork-accent', Boolean(cover));
  });
  onCleanup(() => {
    forced?.removeEventListener('change', forcedChanged);
    for (const name of published.keys()) root.style.removeProperty(`--artwork-${name}`);
    root.removeAttribute('data-artwork-accent');
  });
  return null;
}
