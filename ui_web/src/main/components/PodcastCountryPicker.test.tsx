import { cleanup, render } from '@solidjs/testing-library';
import { createSignal } from 'solid-js';
import { afterEach, expect, it, vi } from 'vitest';
import { PodcastCountryPicker } from './PodcastCountryPicker';
import type { PodcastCountryState } from '../../lib/podcastCountry';

afterEach(cleanup);

it('keeps showing the chosen country when the country list is read again', () => {
  const [countries, setCountries] = createSignal(['af', 'es', 'us']);
  const [country] = createSignal<string | undefined>('us');
  const state = {
    podcastCountry: country, podcastCountries: countries, countryBusy: () => false,
    choosePodcastCountry: vi.fn(), loadPodcastCountry: vi.fn(), resetPodcastCountry: vi.fn(),
  } as unknown as PodcastCountryState;
  const view = render(() => <PodcastCountryPicker state={state} />);
  const select = view.container.querySelector('select')!;
  expect(select.value).toBe('us');
  setCountries(['af', 'es', 'us']);
  expect(select.value).toBe('us');
});
