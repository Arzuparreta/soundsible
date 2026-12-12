import { For, Show } from 'solid-js';
import { COLOR_MODES } from '../boot/appearancePolicy.js';
import { THEMES, type ColorMode, type Theme } from '../boot/themes';
import { effectiveAccentSource, effectiveCustomScheme, saveAccentSource, saveCustomScheme, type CustomColors } from '../lib/colorPreferences';
import { t, locale, setLocale, LOCALES, type Locale } from '../lib/i18n';
import { CustomColorEditor } from './CustomColorEditor';
import { ChoiceGroup, SelectRow, SettingsGroup, SwitchRow } from './SettingsRows';
import styles from './AppearanceSettingsView.module.css';

const labels = {
  system: 'settings.themeSystem',
  dark: 'settings.themeDark',
  light: 'settings.themeLight',
  custom: 'settings.themeCustom',
} as const;
const choices = <T extends Theme>(values: readonly T[]) =>
  values.map(value => ({ value, label: t(labels[value]) }));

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
      options={choices(THEMES)}>
      <Show when={props.theme === 'custom'}>
        <CustomColorEditor colors={props.colors} apply={colors => props.onTheme('custom', colors)}>
          <div class={styles.mode} data-custom-mode>
            <ChoiceGroup<ColorMode> label={t('settings.customScheme')} layout="grid"
              value={effectiveCustomScheme()} options={choices(COLOR_MODES)}
              onChange={mode => { saveCustomScheme(mode); props.onTheme('custom'); }} />
          </div>
        </CustomColorEditor>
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
