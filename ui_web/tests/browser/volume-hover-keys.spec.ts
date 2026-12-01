import { expect, test } from '@playwright/test';
import { mockMusicEngine } from './music-browser-fixture';

test('bare Up/Down change the volume only while the pointer rests on it', async ({ page, isMobile }) => {
  test.skip(isMobile, 'hover needs a mouse');
  await mockMusicEngine(page);
  await page.goto('/player/#/songs');
  await page.getByRole('button', { name: /Reproducir Canción de biblioteca 320/ }).click();

  const badge = page.locator('[data-omni-player] [data-volume-control]');
  const slider = badge.getByRole('slider');
  const level = async () => Number(await slider.inputValue());
  await expect(slider).toBeVisible();
  // Start from the middle so both directions have room.
  await slider.fill('50');
  await slider.blur();
  await page.mouse.move(0, 0);

  // Away from the control the keys keep their page meaning.
  await page.keyboard.press('ArrowUp');
  expect(await level()).toBe(50);

  // Over it, no click needed, and focus stays where it was.
  await badge.hover();
  await page.keyboard.press('ArrowUp');
  await expect.poll(level).toBe(55);
  await page.keyboard.press('ArrowDown');
  await page.keyboard.press('ArrowDown');
  await expect.poll(level).toBe(45);
  await expect(slider).not.toBeFocused();

  await page.mouse.move(0, 0);
  await page.keyboard.press('ArrowUp');
  expect(await level()).toBe(45);
});
