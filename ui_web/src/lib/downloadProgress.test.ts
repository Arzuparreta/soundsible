import { describe, expect, it } from 'vitest';
import { countedFraction, downloadFraction, downloadPercent } from './downloadProgress';

describe('download progress', () => {
  it('fills with the percent the engine reports while downloading', () => {
    expect(downloadFraction({ status: 'downloading', progress_percent: 42 })).toBe(0.42);
    expect(downloadFraction({ status: 'downloading', progress_percent: 140 })).toBe(1);
  });

  it('says only "working on it" until a percent exists', () => {
    expect(downloadFraction({ status: 'pending' })).toBeNull();
    expect(downloadFraction(null)).toBeUndefined();
    expect(downloadFraction({ status: 'downloading', progress_percent: 0 })).toBe(0);
    expect(downloadFraction({ status: 'downloading', progress_percent: null })).toBeNull();
    expect(downloadFraction({ status: 'downloading', progress_percent: Number.NaN })).toBeNull();
  });

  it('stays full once every byte is in, while it is processed or listed', () => {
    expect(downloadFraction({ status: 'downloading', phase: 'processing', progress_percent: null })).toBe(1);
    expect(downloadFraction({ status: 'completed' })).toBe(1);
  });

  it('keeps the percent a failure stopped at for the downloads page', () => {
    expect(downloadPercent({ progress_percent: 61 })).toBe(61);
    expect(downloadPercent({})).toBeNull();
  });
});

describe('counted downloads', () => {
  it('fills with what has arrived out of the total, and turns while there is no total', () => {
    expect(countedFraction(3, 12)).toBe(0.25);
    expect(countedFraction(14, 12)).toBe(1);
    expect(countedFraction(0, 0)).toBeNull();
  });
});
