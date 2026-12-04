import { expect, test } from '@playwright/test';
import AxeBuilder from '@axe-core/playwright';
import { CUSTOM_COLORS_KEY, contrast, deriveCustomColors } from '../../src/boot/customColors.js';
import { mockMusicEngine, openMusicPlayer } from './music-browser-fixture';

const path = '/player/#/settings/appearance';
const colors = { canvas: '#fbe9f3', accent: '#e8b3bc' };

test('retired presets resolve to System on first paint and follow the OS', async ({ page }) => {
  await mockMusicEngine(page);
  await page.addInitScript(() => localStorage.setItem('theme', 'pure-black'));
  await page.emulateMedia({ colorScheme: 'light' });
  await page.goto(path);
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'light');
  await expect(page.getByRole('radiogroup', { name: 'Tema', exact: true }).getByRole('radio', { name: 'Sistema', exact: true })).toBeChecked();
  await page.emulateMedia({ colorScheme: 'dark' });
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'dark');
});

test('custom colors preview live, survive reload and tint the normal and DJ player', async ({ page }, info) => {
  await mockMusicEngine(page);
  await page.route('**/api/static/cover/**', route => route.fulfill({
    contentType: 'image/svg+xml',
    body: '<svg xmlns="http://www.w3.org/2000/svg" width="720" height="720"><defs><linearGradient id="cover"><stop stop-color="#ff4010"/><stop offset="0.5" stop-color="#c020e0"/><stop offset="1" stop-color="#0080ff"/></linearGradient></defs><rect width="720" height="720" fill="url(#cover)"/></svg>',
  }));
  await page.goto(path);
  const root = page.locator('html');
  const custom = page.getByRole('radio', { name: 'Personalizado', exact: true });
  const canvas = page.getByRole('textbox', { name: 'Fondo (HEX)' });
  const accent = page.getByRole('textbox', { name: 'Acento (HEX)' });
  await custom.check();
  const modes = page.getByRole('radiogroup', { name: 'Modo de color', exact: true });
  await expect(modes.getByRole('radio', { name: 'Sistema' })).toBeChecked();
  await modes.getByRole('radio', { name: 'Claro' }).check();
  await expect(root).toHaveAttribute('data-theme', 'light');
  await canvas.fill(colors.canvas);
  await canvas.press('Enter');
  await accent.fill('bad input');
  await accent.press('Tab');
  await expect(accent).toHaveAttribute('aria-invalid', 'true');
  await expect(page.getByText('Introduce un color hexadecimal', { exact: false })).toBeVisible();
  await accent.fill(colors.accent);
  await accent.press('Enter');
  await expect.poll(() => page.evaluate(key => JSON.parse(localStorage.getItem(key) || 'null'), CUSTOM_COLORS_KEY)).toEqual(colors);
  await page.reload();
  await expect(custom).toBeChecked();
  await expect(canvas).toHaveValue(colors.canvas);
  await expect(page.locator('meta[name="theme-color"]')).toHaveAttribute('content', deriveCustomColors(colors, 'light').tokens['bg-base']);
  await expect(page.locator('#startup-screen')).toHaveCount(0);
  expect((await new AxeBuilder({ page }).include('main').withTags(['wcag2a', 'wcag2aa']).analyze()).violations).toEqual([]);

  // An edit that an agent supersedes must not be saved again on blur.
  await canvas.fill('#110022');
  await page.evaluate(() => {
    window.soundsibleAppearance!.set({ theme: 'custom', colors: { canvas: '#203163', accent: '#83e6bc' } });
  });
  await expect(canvas).toHaveValue('#203163');
  await canvas.press('Tab');
  await expect(canvas).toHaveValue('#203163');
  await page.emulateMedia({ colorScheme: 'dark' });
  await expect(root).toHaveAttribute('data-theme', 'light');
  await page.emulateMedia({ colorScheme: 'light' });

  await page.getByRole('radiogroup', { name: 'Tema', exact: true }).getByRole('radio', { name: 'Sistema', exact: true }).check();
  await expect(root).not.toHaveAttribute('data-custom-colors');
  await expect(root).toHaveAttribute('data-theme', 'light');
  await custom.check();
  await expect(accent).toHaveValue('#83e6bc');
  await accent.fill('#bad input');
  const reset = page.getByRole('button', { name: 'Restablecer colores' });
  const position = { x: 12, y: 4 };
  if (info.project.name.endsWith('mobile')) await reset.tap({ position });
  else await reset.click({ position });
  await expect(accent).toHaveValue('#78dcca');
  await accent.fill('invalid');
  await accent.press('Tab');
  await expect(accent).toHaveAttribute('aria-invalid', 'true');
  await reset.click();
  await expect(accent).toHaveValue('#78dcca');
  await expect(accent).not.toHaveAttribute('aria-invalid');
  const paleColors = { canvas: '#909090', accent: '#0033cc' };
  const { tokens } = deriveCustomColors(paleColors, 'light');
  await page.evaluate(value => window.soundsibleAppearance!.set({ theme: 'custom', colors: value }), paleColors);
  await page.goto('/player/#/settings/accessibility');
  await page.getByRole('checkbox').first().check();
  await page.getByRole('button', { name: 'Grande', exact: true }).click();
  const activeColors = await root.evaluate(el => {
    const styles = getComputedStyle(el);
    return {
      accent: styles.getPropertyValue('--accent-ink').trim(),
      active: styles.getPropertyValue('--bg-active').trim(),
      edge: styles.getPropertyValue('--hairline-strong').trim(),
    };
  });
  expect(activeColors.accent).toBe(tokens['accent-ink']);
  expect(contrast(activeColors.accent, activeColors.active)).toBeGreaterThanOrEqual(4.5);
  expect(contrast(activeColors.edge, activeColors.active)).toBeGreaterThanOrEqual(3);
  expect((await new AxeBuilder({ page }).include('main').withTags(['wcag2a', 'wcag2aa']).analyze()).violations).toEqual([]);
  await openMusicPlayer(page);
  const stage = page.locator('[data-player-stage]').first();
  await expect(stage).toBeVisible();
  await expect.poll(() => stage.locator('[data-player-backdrop="active"]').evaluate(el =>
    el.hasAttribute('data-rasterized') || getComputedStyle(el).backgroundImage.includes('library-track-320'),
  )).toBe(true);
  expect(await stage.evaluate(el => getComputedStyle(el).getPropertyValue('--stage-base').trim())).toBe(tokens['bg-base']);
  expect(await stage.evaluate(el => getComputedStyle(el).getPropertyValue('--stage-sheet').trim())).toBe(tokens['bg-elevated']);
  expect(await stage.evaluate(el => getComputedStyle(el).getPropertyValue('--stage-wash').trim())).toContain('linear-gradient');
  await page.getByRole('tab', { name: 'DJ', exact: true }).click();
  await expect(page.locator('[data-player-stage-mode="auto"]')).toBeVisible();

  if (info.project.name.startsWith('chromium')) {
    await page.emulateMedia({ forcedColors: 'active' });
    expect(await root.evaluate(el => getComputedStyle(el).getPropertyValue('--ink-primary').trim())).toBe('CanvasText');
    expect(await stage.evaluate(el => getComputedStyle(el).getPropertyValue('--stage-backdrop-opacity').trim())).toBe('0');
    expect(await stage.evaluate(el => getComputedStyle(el).getPropertyValue('--stage-sheet').trim())).toBe('Canvas');
    await page.emulateMedia({ forcedColors: 'none' });
  }

});

test('a color publication in another tab repaints an open player without a reload', async ({ page, context }) => {
  await mockMusicEngine(page);
  await page.goto(path);
  await expect(page.getByRole('radio', { name: 'Sistema', exact: true })).toBeVisible();
  const previous = await page.evaluate(() => window.soundsibleAppearance!.get());
  const other = await context.newPage();
  await mockMusicEngine(other);
  await other.goto(path);
  await expect(other.getByRole('radio', { name: 'Sistema', exact: true })).toBeVisible();
  await other.evaluate(value => window.soundsibleAppearance!.set({ theme: 'custom', colors: value }), colors);
  await expect(page.locator('html')).toHaveAttribute('data-custom-colors', '');
  await expect(page.getByRole('textbox', { name: 'Fondo (HEX)' })).toHaveValue(colors.canvas);
  await other.close();
  await page.evaluate(value => window.soundsibleAppearance!.set(value), previous);
  await expect(page.getByRole('radiogroup', { name: 'Tema', exact: true }).getByRole('radio', { name: 'Sistema', exact: true })).toBeChecked();
  expect(await page.evaluate(() => window.soundsibleAppearance!.get())).toEqual(previous);
  await page.reload();
  await expect(page.getByRole('radiogroup', { name: 'Tema', exact: true }).getByRole('radio', { name: 'Sistema', exact: true })).toBeChecked();
  expect(await page.evaluate(() => window.soundsibleAppearance!.get())).toEqual(previous);
});

test('linked sliders keep a fixed hue scale and remember the link and scheme', async ({ page }) => {
  await mockMusicEngine(page);
  await page.goto(path);
  const root = page.locator('html');
  const custom = page.getByRole('radio', { name: 'Personalizado', exact: true });
  await custom.check();
  const modes = page.getByRole('radiogroup', { name: 'Modo de color', exact: true });
  const system = modes.getByRole('radio', { name: 'Sistema' });
  const light = modes.getByRole('radio', { name: 'Claro' });
  await expect(system).toBeChecked();
  await expect(root).toHaveAttribute('data-theme', 'dark');
  await page.emulateMedia({ colorScheme: 'light' });
  await expect(root).toHaveAttribute('data-theme', 'light');
  await expect(system).toBeChecked();
  await light.check();
  await page.emulateMedia({ colorScheme: 'dark' });
  await expect(root).toHaveAttribute('data-theme', 'light');

  const stored = () => page.evaluate(() => window.soundsibleAppearance!.get().colors);
  const initial = await stored();
  const canvas = page.getByRole('slider', { name: 'Fondo' });
  const accent = page.getByRole('slider', { name: 'Acento' });
  const link = page.getByRole('switch', { name: 'Vincular tonos' });
  const values = () => Promise.all([canvas.inputValue(), accent.inputValue()]).then(values => values.map(Number));
  const delta = 8;
  const nextHue = (hue: number) => (hue + delta) % 360;
  const advance = async (slider: typeof canvas) => {
    for (let step = 0; step < delta; step++) await slider.press('ArrowRight');
  };
  await link.click();
  await expect(link).toBeChecked();
  expect(await stored()).toEqual(initial);
  const start = await values();
  await advance(canvas);
  expect(await values()).toEqual(start.map(nextHue));
  const moved = await stored();
  expect(moved.canvas).not.toBe(initial.canvas);
  expect(moved.accent).not.toBe(initial.accent);

  await advance(accent);
  expect(await values()).toEqual(start.map(nextHue).map(nextHue));
  const linkedPair = await stored();
  expect(linkedPair.canvas).not.toBe(moved.canvas);
  expect(linkedPair.accent).not.toBe(moved.accent);

  await page.getByRole('radiogroup', { name: 'Tema', exact: true }).getByRole('radio', { name: 'Sistema', exact: true }).check();
  await expect(canvas).toHaveCount(0);
  await custom.check();
  await expect(link).toBeChecked();
  await page.reload();
  await expect(link).toBeChecked();
  await expect(light).toBeChecked();
  await system.check();
  await expect(root).toHaveAttribute('data-theme', 'dark');
  await page.emulateMedia({ colorScheme: 'light' });
  await expect(root).toHaveAttribute('data-theme', 'light');
  await expect(link).toBeChecked();

  await link.click();
  await expect(link).not.toBeChecked();
  expect(await stored()).toEqual(linkedPair);
  const exact = page.getByRole('textbox', { name: 'Acento (HEX)' });
  await exact.fill('#888888');
  await exact.press('Enter');
  await expect(exact).toHaveValue('#888888');
  const originalCanvas = await canvas.inputValue();
  await accent.press('End');
  await expect(exact).not.toHaveValue('#888888');
  await expect(canvas).toHaveValue(originalCanvas);
});
