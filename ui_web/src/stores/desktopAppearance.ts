import { THEME_COLORS } from '../boot/themes';
import { deriveCustomColors } from '../boot/customColors.js';
import { desktopBridge } from '../lib/desktopBridge';
import { effectiveCustomScheme, resolvedCustomPalette, type DesktopVariants } from '../lib/colorPreferences';
import { api } from '../lib/api';
import { ownerToken } from '../lib/config';
import { state, type Theme } from './core';

/**
 * Tell the desktop shell which palette to paint.
 *
 * The shell owns the window before the player does — first run, engine
 * starting, engine failed — and it lives at another origin, so it can see
 * neither this localStorage nor this document. The engine writes the answer to
 * a file both sides can reach. An owner token is only injected into
 * /player/desktop/, so its presence *is* "I am inside the shell"; everywhere
 * else this is a no-op.
 *
 * Best-effort on purpose: a preference the shell never hears about is a stale
 * splash screen, not a reason to refuse the theme the listener just chose.
 */
let pendingAnnouncement: Theme | undefined;
let announcementTimer: ReturnType<typeof setTimeout> | undefined;
let sendingAppearance = false;

async function sendAppearance(): Promise<void> {
  if (sendingAppearance || !pendingAnnouncement) return;
  const theme = pendingAnnouncement;
  pendingAnnouncement = undefined;
  sendingAppearance = true;
  try {
    const bridge = desktopBridge();
    let colors: Record<string, string> = THEME_COLORS;
    let variants: DesktopVariants | undefined;
    if (theme === 'custom') {
      const { scheme, tokens } = resolvedCustomPalette(state.customColors);
      colors = { ...THEME_COLORS, ...tokens, [`custom-${scheme}`]: tokens['bg-base'] };
      if (effectiveCustomScheme() === 'system') variants = {
        light: deriveCustomColors(state.customColors, 'light').tokens,
        dark: deriveCustomColors(state.customColors, 'dark').tokens,
      };
    }
    if (bridge) await bridge.appearance(theme, colors, variants);
    else if (ownerToken()) await api.setDesktopAppearance(theme, colors, variants);
  } catch { /* The local document already applied the preference. */ }
  finally {
    sendingAppearance = false;
    if (pendingAnnouncement && !announcementTimer) void sendAppearance();
  }
}

export function queueDesktopAppearance(theme: Theme): void {
  pendingAnnouncement = theme;
  clearTimeout(announcementTimer);
  announcementTimer = undefined;
  if (theme === 'custom') {
    // Color pickers can emit at pointer-move frequency. Keep disk writes small
    // and ordered while the WebView itself repaints on every input.
    announcementTimer = setTimeout(() => {
      announcementTimer = undefined;
      void sendAppearance();
    }, 120);
  } else {
    void sendAppearance();
  }
}
