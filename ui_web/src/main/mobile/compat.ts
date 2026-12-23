/**
 * Compatibility layer for Huawei EMUI / HarmonyOS and older Chromium-based
 * Android WebViews (notably `com.huawei.webview` 114 on EMUI / Android 10).
 * Installed before app modules evaluate so missing Chromium 119-120 APIs cannot
 * break Solid reactive updates and Mali/legacy WebViews disable expensive GPU effects.
 */

const HUAWEI_UA_PATTERN = /\b(?:HUAWEI|HONOR|EMUI|HarmonyOS|HW[A-Z0-9-]+)/i;

export function parseChromiumMajor(userAgent: string): number | null {
  const match = /\b(?:Chrome|CriOS)\/(\d+)/.exec(userAgent);
  return match ? Number(match[1]) : null;
}

export function isHuaweiWebViewUserAgent(userAgent: string): boolean {
  return HUAWEI_UA_PATTERN.test(userAgent) && /\bwv\b/i.test(userAgent);
}

export function installWebViewCompat(target: {
  URL?: typeof URL;
  Promise?: typeof Promise;
  Array?: typeof Array;
  navigator?: { userAgent?: string };
  document?: Document;
} = globalThis): void {
  const UrlCtor = target.URL;
  if (UrlCtor && typeof UrlCtor.canParse !== 'function') {
    UrlCtor.canParse = (url: string | URL, base?: string | URL): boolean => {
      try {
        new UrlCtor(url, base);
        return true;
      } catch {
        return false;
      }
    };
  }

  const PromiseCtor = target.Promise as (PromiseConstructor & {
    withResolvers?: <T>() => PromiseWithResolvers<T>;
  }) | undefined;
  if (PromiseCtor && typeof PromiseCtor.withResolvers !== 'function') {
    PromiseCtor.withResolvers = function withResolvers<T>(): PromiseWithResolvers<T> {
      let resolve!: (value: T | PromiseLike<T>) => void;
      let reject!: (reason?: unknown) => void;
      const promise = new PromiseCtor<T>((res, rej) => {
        resolve = res;
        reject = rej;
      });
      return { promise, resolve, reject };
    };
  }

  const arrayProto = target.Array?.prototype as unknown as Record<string, unknown> | undefined;
  if (arrayProto) {
    if (typeof arrayProto.findLast !== 'function') {
      Object.defineProperty(arrayProto, 'findLast', {
        configurable: true,
        writable: true,
        value<T>(this: T[], predicate: (value: T, index: number, obj: T[]) => unknown, thisArg?: unknown): T | undefined {
          for (let i = this.length - 1; i >= 0; i--) {
            if (predicate.call(thisArg, this[i], i, this)) return this[i];
          }
          return undefined;
        },
      });
    }
    if (typeof arrayProto.findLastIndex !== 'function') {
      Object.defineProperty(arrayProto, 'findLastIndex', {
        configurable: true,
        writable: true,
        value<T>(this: T[], predicate: (value: T, index: number, obj: T[]) => unknown, thisArg?: unknown): number {
          for (let i = this.length - 1; i >= 0; i--) {
            if (predicate.call(thisArg, this[i], i, this)) return i;
          }
          return -1;
        },
      });
    }
    if (typeof arrayProto.toSorted !== 'function') {
      Object.defineProperty(arrayProto, 'toSorted', {
        configurable: true,
        writable: true,
        value<T>(this: T[], compareFn?: (a: T, b: T) => number): T[] {
          return [...this].sort(compareFn);
        },
      });
    }
    if (typeof arrayProto.toReversed !== 'function') {
      Object.defineProperty(arrayProto, 'toReversed', {
        configurable: true,
        writable: true,
        value<T>(this: T[]): T[] {
          return [...this].reverse();
        },
      });
    }
  }

  const ua = target.navigator?.userAgent ?? '';
  const major = parseChromiumMajor(ua);
  const needsCompat = (major !== null && major < 120) || isHuaweiWebViewUserAgent(ua);
  if (needsCompat && target.document?.documentElement) {
    target.document.documentElement.dataset.webviewCompat = major !== null ? `chromium${major}` : 'huawei';
  }
}
