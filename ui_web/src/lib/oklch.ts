export interface PolarColor {
  lightness: number;
  chroma: number;
  hue: number;
}

export const wrapHue = (hue: number) => ((hue % 360) + 360) % 360;

export function toPolar(red: number, green: number, blue: number): PolarColor {
  const linear = (channel: number) => {
    const value = channel / 255;
    return value <= 0.04045 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4;
  };
  const r = linear(red), g = linear(green), b = linear(blue);
  const l = Math.cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b);
  const m = Math.cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b);
  const s = Math.cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b);
  const a = 1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s;
  const bAxis = 0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s;
  const chroma = Math.hypot(a, bAxis);
  return {
    lightness: 0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s,
    chroma,
    hue: chroma < 0.0001 ? 0 : wrapHue(Math.atan2(bAxis, a) * 180 / Math.PI),
  };
}

export function hexToPolar(hex: string): PolarColor {
  return toPolar(parseInt(hex.slice(1, 3), 16), parseInt(hex.slice(3, 5), 16), parseInt(hex.slice(5, 7), 16));
}

export function polarToHex({ lightness, chroma, hue }: PolarColor): string {
  const angle = hue * Math.PI / 180;
  const channels = (c: number) => {
    const a = c * Math.cos(angle), b = c * Math.sin(angle);
    const l = (lightness + 0.3963377774 * a + 0.2158037573 * b) ** 3;
    const m = (lightness - 0.1055613458 * a - 0.0638541728 * b) ** 3;
    const s = (lightness - 0.0894841775 * a - 1.291485548 * b) ** 3;
    return [
      +4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
      -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
      -0.0041960863 * l - 0.7034186147 * m + 1.707614701 * s,
    ];
  };
  let rgb = channels(chroma);
  if (!rgb.every(value => value >= -0.000001 && value <= 1.000001)) {
    let low = 0, high = chroma;
    for (let step = 0; step < 12; step++) {
      const middle = (low + high) / 2;
      if (channels(middle).every(value => value >= 0 && value <= 1)) low = middle;
      else high = middle;
    }
    rgb = channels(low);
  }
  return '#' + rgb.map(value => {
    const encoded = value <= 0.0031308 ? 12.92 * value : 1.055 * value ** (1 / 2.4) - 0.055;
    return Math.round(Math.max(0, Math.min(1, encoded)) * 255).toString(16).padStart(2, '0');
  }).join('');
}
