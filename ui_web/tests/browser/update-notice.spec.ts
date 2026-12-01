import { expect, test } from '@playwright/test';
import { mockMusicEngine } from './music-browser-fixture';

test('Settings → About installs a newer release and reloads on the new version', async ({ page }) => {
  await mockMusicEngine(page);
  let current = '0.43.0';
  const applied: string[] = [];
  await page.route((url) => url.pathname.startsWith('/api/updates'), async (route) => {
    if (route.request().method() === 'POST') {
      applied.push(new URL(route.request().url()).pathname);
      current = '0.44.0';
      await route.fulfill({ status: 202, json: { status: 'restarting', version: '0.44.0' } });
      return;
    }
    const available = current === '0.43.0';
    await route.fulfill({
      json: {
        current, latest: '0.44.0', notes_url: 'https://example.invalid/v0.44.0',
        available, can_apply: available, reason: null, error: null,
        guide: 'https://example.invalid/INSTALL.md#9-updating', checking: false,
      },
    });
  });

  await page.goto('/player/#/settings/about');
  await expect(page.getByText('Soundsible 0.44.0 está disponible')).toBeVisible();
  await expect(page.getByRole('link', { name: 'Novedades' })).toHaveAttribute('href', 'https://example.invalid/v0.44.0');

  const reloaded = page.waitForEvent('load');
  await page.getByRole('button', { name: 'Descargar y reiniciar' }).click();
  await expect(page.getByRole('button', { name: 'Actualizando y reiniciando…' })).toBeDisabled();
  expect(applied).toEqual(['/api/updates/apply']);
  // The engine answers with the new version: the player loads its new bundle.
  await reloaded;
  await expect(page.getByText('Soundsible 0.44.0 está disponible')).toHaveCount(0);
});

test('an installation that cannot update itself links to the manual steps', async ({ page }) => {
  await mockMusicEngine(page);
  await page.route((url) => url.pathname === '/api/updates', (route) => route.fulfill({
    json: {
      current: '0.43.0', latest: '0.44.0', notes_url: null,
      available: true, can_apply: false, reason: 'unsupported', error: null,
      guide: 'https://example.invalid/DOCKER.md#update-or-restart-soundsible', checking: false,
    },
  }));

  await page.goto('/player/#/settings/about');
  await expect(page.getByText('Esta instalación se actualiza a mano.')).toBeVisible();
  await expect(page.getByRole('link', { name: 'Cómo actualizar' })).toHaveAttribute('href', /DOCKER\.md#update-or-restart-soundsible$/);
  await expect(page.getByRole('button', { name: 'Descargar y reiniciar' })).toHaveCount(0);
});

test('the notice appears once the engine has finished asking GitHub', async ({ page }) => {
  await mockMusicEngine(page);
  let asked = 0;
  await page.route((url) => url.pathname === '/api/updates', (route) => {
    asked += 1;
    const checking = asked === 1;
    return route.fulfill({
      json: {
        current: '0.0.0-edge+c66d0d9', latest: checking ? null : '0.44.0', notes_url: null,
        available: !checking, can_apply: false, reason: checking ? null : 'unsupported', error: null,
        guide: 'https://example.invalid/DOCKER.md#update-or-restart-soundsible', checking,
      },
    });
  });

  await page.goto('/player/#/settings/about');
  await expect(page.getByText('Soundsible 0.44.0 está disponible')).toBeVisible();
  expect(asked).toBeGreaterThan(1);
});

test('Check for updates asks the engine at once and shows what GitHub answered', async ({ page }) => {
  await mockMusicEngine(page);
  let checked = false;
  await page.route((url) => url.pathname.startsWith('/api/updates'), async (route) => {
    if (route.request().method() === 'POST') checked = true;
    const available = checked;
    await route.fulfill({
      json: {
        current: '0.43.0', latest: available ? '0.44.0' : '0.43.0', notes_url: 'https://example.invalid/v0.44.0',
        available, can_apply: false, reason: available ? 'unsupported' : null, error: null,
        guide: 'https://example.invalid/DOCKER.md#update-or-restart-soundsible', checking: false,
        enabled: true, check_failed: false,
      },
    });
  });

  await page.goto('/player/#/settings/about');
  await expect(page.getByText('Soundsible 0.44.0 está disponible')).toHaveCount(0);
  await page.getByRole('button', { name: 'Buscar actualizaciones' }).click();
  await expect(page.getByText('Soundsible 0.44.0 está disponible')).toBeVisible();
  await expect(page.getByRole('link', { name: 'Cómo actualizar' })).toBeVisible();
  expect(checked).toBe(true);
});
