import { For, Show } from 'solid-js';
import type { Theme } from '../boot/themes';
import { effectiveAccentSource, saveAccentSource, type CustomColors } from '../lib/colorPreferences';
import { t, locale, setLocale, LOCALES, type Locale } from '../lib/i18n';
import { CustomColorEditor } from './CustomColorEditor';
import { ChoiceGroup, SelectRow, SettingsGroup, SwitchRow } from './SettingsRows';

const themes = [
  { value: 'system', label: 'settings.themeSystem' },
  { value: 'dark', label: 'settings.themeDark' },
  { value: 'light', label: 'settings.themeLight' },
  { value: 'custom', label: 'settings.themeCustom' },
] as const;

/** Shared by the browser player, desktop WebView and offline Android client. */
export function AppearanceSettingsView(props: {
  theme: Theme;
  colors: CustomColors;
  onTheme: (theme: Theme, colors?: CustomColors) => void;
}) {
  const artwork = () => effectiveAccentSource(props.theme) === 'artwork';
  return <>
    <ChoiceGroup<Theme> anchor="theme" label={t('settings.theme')} layout="grid"
      value={props.theme} onChange={props.onTheme}
      options={themes.map(({ value, label }) => ({ value, label: t(label) }))}>
      <Show when={props.theme === 'custom'}>
        <CustomColorEditor colors={props.colors} apply={colors => props.onTheme('custom', colors)} />
      </Show>
      <SettingsGroup>
        <SwitchRow anchor="accent-source" label={t('settings.accentSource')} hint={t('settings.accentArtworkHint')}
          checked={artwork()} onChange={() => saveAccentSource(artwork() ? 'fixed' : 'artwork')} />
      </SettingsGroup>
    </ChoiceGroup>
    <SettingsGroup><SelectRow anchor="language" label={t('settings.language')} value={locale()} onChange={value => void setLocale(value as Locale)}>
      <For each={LOCALES}>{language => <option value={language.code}>{language.native}</option>}</For>
    </SelectRow></SettingsGroup>
  </>;
}
