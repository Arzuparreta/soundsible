import { describe, expect, it } from 'vitest';
import { installWebViewCompat, isHuaweiWebViewUserAgent, parseChromiumMajor } from './compat';

describe('parseChromiumMajor & Huawei UA detection', () => {
  it('extracts Chromium major version and identifies Huawei WebView user agents', () => {
    const huaweiUa =
      'Mozilla/5.0 (Linux; Android 10; EVE-LX9 Build/HUAWEIEVE-LX9; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/114.0.5735.196 Mobile Safari/537.36';
    expect(parseChromiumMajor(huaweiUa)).toBe(114);
    expect(isHuaweiWebViewUserAgent(huaweiUa)).toBe(true);
    expect(isHuaweiWebViewUserAgent('Mozilla/5.0 (Linux; Android 14; Pixel 8; wv) Chrome/126.0.0.0 Mobile')).toBe(false);
    expect(parseChromiumMajor('Mozilla/5.0')).toBeNull();
  });
});

describe('installWebViewCompat', () => {
  it('polyfills URL.canParse, Promise.withResolvers, and Array helpers when missing', () => {
    class FakeURL extends URL {}
    Object.defineProperty(FakeURL, 'canParse', { value: undefined, writable: true, configurable: true });
    class FakePromise<T> extends Promise<T> {}
    Object.defineProperty(FakePromise, 'withResolvers', { value: undefined, writable: true, configurable: true });
    class FakeArray<T> extends Array<T> {}
    for (const key of ['findLast', 'findLastIndex', 'toSorted', 'toReversed']) {
      Object.defineProperty(FakeArray.prototype, key, { value: undefined, writable: true, configurable: true });
    }

    const root = document.createElement('html');
    installWebViewCompat({
      URL: FakeURL as unknown as typeof URL,
      Promise: FakePromise as unknown as typeof Promise,
      Array: FakeArray as unknown as typeof Array,
      navigator: { userAgent: 'Mozilla/5.0 (Linux; Android 10; EVE-LX9 Build/HUAWEIEVE-LX9; wv) Chrome/114.0.5735.196 Mobile' },
      document: { documentElement: root } as unknown as Document,
    });

    expect(typeof FakeURL.canParse).toBe('function');
    expect(FakeURL.canParse('/api/static/cover/t1', 'https://localhost/#/')).toBe(true);
    expect(FakeURL.canParse('http://[::1')).toBe(false);

    expect(typeof FakePromise.withResolvers).toBe('function');

    const arr = new FakeArray(3, 1, 2) as FakeArray<number> & {
      findLast(fn: (v: number) => boolean): number | undefined;
      findLastIndex(fn: (v: number) => boolean): number;
      toSorted(fn?: (a: number, b: number) => number): number[];
      toReversed(): number[];
    };
    expect(arr.findLast((x) => x > 1)).toBe(2);
    expect(arr.findLastIndex((x) => x > 1)).toBe(2);
    expect(arr.toSorted((a, b) => a - b)).toEqual([1, 2, 3]);
    expect(arr.toReversed()).toEqual([2, 1, 3]);
    expect(root.dataset.webviewCompat).toBe('chromium114');
  });
});
