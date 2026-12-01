import AxeBuilder from '@axe-core/playwright';
import { expect, test, type Locator } from '@playwright/test';
import { mockMusicEngine } from './music-browser-fixture';

const cover = (hue: number) => `data:image/svg+xml,${encodeURIComponent(
  `<svg xmlns="http://www.w3.org/2000/svg" width="120" height="120"><rect width="120" height="120" fill="hsl(${hue} 55% 45%)"/></svg>`,
)}`;

const albums = Array.from({ length: 14 }, (_, index) => ({
  kind: 'album', name: `Disco ${index + 1}`, artist: 'Grupo', cover: cover(index * 25),
  destination: `/album/Disco%20${index + 1}?artist=Grupo`,
}));

/** The rail's cards against its column: the first whole card, the first one the
 * far edge cuts, and the scroll offset. */
function position(rail: Locator) {
  return rail.evaluate((track) => {
    const column = track.parentElement!.getBoundingClientRect();
    const cards = [...track.children].map((card) => card.getBoundingClientRect());
    return {
      first: cards.findIndex((card) => card.left >= column.left - 1),
      cut: cards.findIndex((card) => card.right > column.right + 1),
      scroll: track.scrollLeft,
      end: track.scrollWidth - track.clientWidth,
    };
  });
}

test.skip(({ isMobile }) => isMobile, 'touch scrolls a rail directly; the arrows belong to a mouse');

test('rail arrows appear near an edge with more that way and page by whole cards', async ({ page }) => {
  await mockMusicEngine(page);
  await page.route('**/api/library/saved-entities', (route) => route.fulfill({ json: { entities: albums } }));
  await page.goto('/player/#/');
  const shelf = page.getByRole('region', { name: 'Álbumes', exact: true });
  const rail = shelf.locator('[data-layout="rail"]');
  const next = shelf.locator('[data-rail-arrow="next"]');
  const prev = shelf.locator('[data-rail-arrow="prev"]');
  const firstCard = shelf.getByRole('link', { name: 'Disco 1', exact: true });
  await expect(firstCard).toBeVisible();
  const box = (await rail.locator('..').boundingBox())!;
  const y = box.y + box.height / 3;
  const nearStart = () => page.mouse.move(box.x + 20, y);
  const nearEnd = () => page.mouse.move(box.x + box.width - 20, y);

  // The middle stays clear, and the start has nothing behind it.
  await page.mouse.move(box.x + box.width / 2, y);
  await expect(next).toBeHidden();
  await nearStart();
  await expect(prev).toBeHidden();
  await nearEnd();
  await expect(next).toBeVisible();

  // A press leaves keyboard focus where it was.
  await firstCard.focus();
  const { cut } = await position(rail);
  await next.click();
  // The card the far edge cut is now the first.
  await expect.poll(async () => (await position(rail)).first).toBe(cut);
  await expect(firstCard).toBeFocused();
  await expect(next).toBeVisible();
  await expect(prev).toBeHidden();
  // Out of the accessibility tree and the tab order, like a scrollbar.
  const shelfId = await shelf.getAttribute('aria-labelledby');
  expect((await new AxeBuilder({ page }).include(`section[aria-labelledby="${shelfId}"]`).analyze()).violations).toEqual([]);

  await nearStart();
  await expect(prev).toBeVisible();
  await prev.click();
  await expect.poll(async () => (await position(rail)).scroll).toBe(0);
  await expect(prev).toBeHidden();

  // Paging on reaches the end, where the next arrow goes.
  await nearEnd();
  for (let at = await position(rail); at.scroll < at.end - 1; at = await position(rail)) {
    await next.click();
    await expect.poll(async () => (await position(rail)).scroll).toBeGreaterThan(at.scroll);
  }
  await expect(next).toBeHidden();
});
