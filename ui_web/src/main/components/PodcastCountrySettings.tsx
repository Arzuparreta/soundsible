import { createMemo, For } from 'solid-js';
import { SettingsGroup, SelectRow } from '../../shell/SettingsRows';
import { SettingsLoad } from '../../shell/SettingsLoad';
import { t } from '../../lib/i18n';
import { countryName, webCountry, type PodcastCountryState } from '../../lib/podcastCountry';
import { toast } from '../../lib/toast';

export function PodcastCountrySettings(props: { state?: PodcastCountryState; disabled?: boolean } = {}) {
  const { countryBusy, podcastCountries, podcastCountry, choosePodcastCountry, loadPodcastCountry } = props.state ?? webCountry;
  // Codes, not fresh objects: a reloaded list keeps its <option>s, so the
  // select keeps showing the chosen country instead of the first one.
  const countries = createMemo(() => [...podcastCountries()].sort((a, b) => countryName(a).localeCompare(countryName(b))));
  return <SettingsLoad load={loadPodcastCountry}><SettingsGroup label={t('nav.podcasts')}>
    <SelectRow anchor="podcast-country" label={t('podcasts.country')} hint={t('podcasts.countryHint')}
      value={podcastCountry() ?? ''} disabled={props.disabled || countryBusy()}
      onChange={code => void choosePodcastCountry(code).catch(() => toast.error(t('settings.toast.notSaved')))}>
      <For each={countries()}>{code => <option value={code}>{countryName(code)}</option>}</For>
    </SelectRow>
  </SettingsGroup></SettingsLoad>;
}
