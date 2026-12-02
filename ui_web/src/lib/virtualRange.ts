import { defaultRangeExtractor, type Range } from '@tanstack/solid-virtual';

export type MaybeAccessor<T> = T | (() => T);

export interface QuantizedRangeOptions {
  count: MaybeAccessor<number>;
  shouldQuantize: MaybeAccessor<boolean>;
  step: MaybeAccessor<number>;
  keepMountedIndex?: MaybeAccessor<number | undefined>;
}

const read = <T,>(value: MaybeAccessor<T>): T =>
  (typeof value === 'function' ? (value as () => T)() : value);

const sameNumbers = (a: readonly number[], b: readonly number[]) =>
  a.length === b.length && a.every((value, index) => value === b[index]);

/**
 * Builds a TanStack Virtual `rangeExtractor` that quantizes window updates into
 * steady batches, keeps `keepMountedIndex` mounted, and returns the previous
 * array reference whenever the rendered indices did not change.
 */
export function createQuantizedRangeExtractor(
  options: QuantizedRangeOptions,
): (range: Range) => number[] {
  let previousRange: number[] = [];
  return (range: Range) => {
    const count = read(options.count);
    const quantize = read(options.shouldQuantize);
    const step = Math.max(1, read(options.step));
    const pinned = options.keepMountedIndex !== undefined ? read(options.keepMountedIndex) : undefined;
    let indexes: number[];
    if (quantize) {
      const qStart = Math.floor(range.startIndex / step) * step;
      const qEnd = Math.ceil((range.endIndex + 1) / step) * step - 1;
      const start = Math.max(0, qStart - range.overscan);
      const end = Math.min(range.count - 1, qEnd + range.overscan);
      indexes = [];
      for (let index = start; index <= end; index += 1) indexes.push(index);
    } else {
      indexes = defaultRangeExtractor(range);
    }
    if (pinned != null && pinned >= 0 && pinned < count && !indexes.includes(pinned)) {
      indexes.push(pinned);
      indexes.sort((a, b) => a - b);
    }
    if (sameNumbers(previousRange, indexes)) return previousRange;
    previousRange = indexes;
    return indexes;
  };
}
