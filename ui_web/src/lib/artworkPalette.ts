import { accentRamp, blend } from '../boot/customColors.js';
import { polarToHex, toPolar } from './oklch';

const SAMPLE_EDGE = 24;
// 4×4 block averages from the shipped 192 px placeholder sent by the cover API.
// Comparing the layout as well as color keeps a blue-slate cover eligible.
const PLACEHOLDER_RGB = [
  '40506c', '6c7e9b', '8190a8', '9fb0ca',
  '1e222a', '646971', '454f61', '8091ad',
  '1a1d24', '6a6e76', '313743', '5a6c8a',
  '293245', '4a4e55', '1d2026', '202839',
];

function isPlaceholder(pixels: Uint8ClampedArray): boolean {
  const cell = SAMPLE_EDGE / 4;
  return PLACEHOLDER_RGB.every((hex, index) => {
    const x = (index % 4) * cell;
    const y = Math.floor(index / 4) * cell;
    const sums = [0, 0, 0];
    for (let dy = 0; dy < cell; dy++) {
      for (let dx = 0; dx < cell; dx++) {
        const offset = ((y + dy) * SAMPLE_EDGE + x + dx) * 4;
        for (let c = 0; c < 3; c++) sums[c] += pixels[offset + c];
      }
    }
    return sums.every((sum, c) => Math.abs(sum / (cell * cell) - parseInt(hex.slice(c * 2, c * 2 + 2), 16)) <= 4);
  });
}

export function sampleArtwork(image: HTMLImageElement): string | null {
  const canvas = document.createElement('canvas');
  canvas.width = canvas.height = SAMPLE_EDGE;
  const context = canvas.getContext('2d');
  if (!context) return null;
  const placeholderSize = image.naturalWidth === 192 && image.naturalHeight === 192;
  // Browsers filter downscaled images differently. At the icon's dimensions,
  // use the same nearest-neighbor pixels for the fingerprint in every engine.
  context.imageSmoothingEnabled = !placeholderSize;
  let pixels: Uint8ClampedArray;
  try {
    context.drawImage(image, 0, 0, SAMPLE_EDGE, SAMPLE_EDGE);
    pixels = context.getImageData(0, 0, SAMPLE_EDGE, SAMPLE_EDGE).data;
  } catch {
    // External thumbnails render normally but cannot always be read.
    return null;
  }
  if (placeholderSize && isPlaceholder(pixels)) return null;

  const bins = Array.from({ length: 12 }, () => ({ weight: 0, a: 0, b: 0, chroma: 0 }));
  let opaque = 0;
  let chromatic = 0;
  for (let offset = 0; offset < pixels.length; offset += 4) {
    if (pixels[offset + 3] < 192) continue;
    opaque++;
    const color = toPolar(pixels[offset], pixels[offset + 1], pixels[offset + 2]);
    if (color.chroma < 0.045 || color.lightness < 0.14 || color.lightness > 0.96) continue;
    chromatic++;
    const weight = Math.min(color.chroma, 0.16);
    const radians = color.hue * Math.PI / 180;
    // Overlapping neighborhoods keep a single hue together at a bin boundary.
    const center = Math.round(color.hue / 30);
    for (const neighbor of [-1, 0, 1]) {
      const bucket = bins[(center + neighbor + 12) % 12];
      bucket.weight += weight;
      bucket.a += Math.cos(radians) * weight;
      bucket.b += Math.sin(radians) * weight;
      bucket.chroma += color.chroma * weight;
    }
  }
  if (opaque < 24 || chromatic < opaque * 0.12) return null;
  const best = bins.reduce((first, second) => first.weight >= second.weight ? first : second);
  return polarToHex({
    hue: Math.atan2(best.b, best.a) * 180 / Math.PI,
    chroma: Math.min(best.chroma / best.weight, 0.16),
    lightness: 0.62,
  });
}

const stageBounds = {
  dark: { pole: '#ffffff', opposite: '#13151a', stage: '#707076' },
  light: { pole: '#000000', opposite: '#ffffff', stage: '#ceced3' },
} as const;

/** Keep the same accent roles legible on both the canvas and the stage veil. */
export function artworkAccent(seed: string, scheme: keyof typeof stageBounds, canvas: string) {
  const { pole, opposite, stage } = stageBounds[scheme];
  return accentRamp(seed, blend(canvas, pole, 0.28), pole, opposite, stage);
}
