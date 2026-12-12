import { usesArtworkAccent } from '../boot/appearancePolicy.js';
import { createEffect, createMemo, createSignal, onCleanup } from 'solid-js';
import { THEME_COLORS } from '../boot/themes';
import { artworkAccent, sampleArtwork } from '../lib/artworkPalette';
import { effectiveAccentSource, staticAppearance } from '../lib/colorPreferences';
import { pageVisible } from '../lib/pageVisibility';
import { currentStageArtwork, loadStageImage } from '../lib/stageBackdrop';
import { state } from '../stores/core';

const SAMPLE_LIMIT = 48;

/** Project the stage's current artwork onto the document's shared accent roles. */
export default function StageAppearance() {
  const root = document.documentElement;
  const artwork = createMemo(currentStageArtwork, undefined, { equals: (a, b) => a?.key === b?.key });
  const enabled = () => usesArtworkAccent(effectiveAccentSource(state.theme), state.highContrast);
  const samples = new Map<string, string | null>();
  const [current, setCurrent] = createSignal<{ key: string; color: string | null }>();

  createEffect(() => {
    const cover = artwork();
    const key = cover?.sampleKey;
    if (!cover || !key || !enabled() || !pageVisible()) return;
    const cached = samples.get(key);
    if (cached !== undefined) {
      setCurrent({ key, color: cached });
      return;
    }
    const lifetime = new AbortController();
    onCleanup(() => lifetime.abort());
    void loadStageImage(cover).then(image => {
      if (!image || lifetime.signal.aborted) return;
      const color = sampleArtwork(image);
      if (samples.size === SAMPLE_LIMIT) samples.delete(samples.keys().next().value!);
      samples.set(key, color);
      setCurrent({ key, color });
    });
  });

  const firstScheme = root.dataset.theme === 'light' ? 'light' : 'dark';
  const first = { scheme: firstScheme, color: root.style.getPropertyValue('--custom-bg-base') || THEME_COLORS[firstScheme] } as const;
  const seed = createMemo(() => {
    const sample = current();
    return enabled() && sample?.key === artwork()?.sampleKey ? sample?.color : undefined;
  });
  const palette = createMemo(() => {
    const color = seed();
    const base = staticAppearance() ?? first;
    return color && artworkAccent(color, base.scheme, base.color);
  });
  createEffect(() => {
    const colors = palette();
    if (!colors) return;
    const entries = Object.entries(colors);
    for (const [role, color] of entries) root.style.setProperty(`--artwork-${role}`, color);
    root.dataset.artworkAccent = '';
    onCleanup(() => {
      for (const [role] of entries) root.style.removeProperty(`--artwork-${role}`);
      delete root.dataset.artworkAccent;
    });
  });

  return null;
}
