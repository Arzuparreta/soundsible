import { For, Show } from 'solid-js';
import type { Theme } from '../boot/themes';
import {
  effectiveCustomScheme, effectiveAccentSource, saveAccentSource, saveCustomScheme, type CustomColors, type CustomScheme,
} from '../lib/colorPreferences';
import { t, locale, setLocale, LOCALES, type Locale } from '../lib/i18n';
import { CustomColorEditor } from './CustomColorEditor';
import { ChoiceGroup, SelectRow, SettingsGroup } from './SettingsRows';

const labels: Record<Theme, () => string> = {
  system: () => t('settings.themeSystem'), dark: () => t('settings.themeDark'),
  light: () => t('settings.themeLight'), custom: () => t('settings.themeCustom'),
};
const order: Theme[] = ['system', 'dark', 'light', 'custom'];
const schemes: CustomScheme[] = ['system', 'light', 'dark'];

/** Shared by the browser player, desktop WebView and offline Android client. */
export function AppearanceSettingsView(props: {
  theme: Theme;
  colors: CustomColors;
  onTheme: (theme: Theme, colors?: CustomColors) => void;
}) {
  return <>
    <ChoiceGroup anchor="theme" label={t('settings.theme')} value={props.theme} onChange={props.onTheme}
      options={order.map(theme => ({ value: theme, label: labels[theme](), hint: theme === 'system' ? t('settings.note.theme') : undefined }))} />
    <ChoiceGroup anchor="accent-source" label={t('settings.accentSource')} value={effectiveAccentSource(props.theme)}
      onChange={saveAccentSource} onReselect={saveAccentSource}
      options={[
        { value: 'artwork', label: t('settings.accentArtwork'), hint: t('settings.accentArtworkHint') },
        { value: 'fixed', label: t('settings.accentFixed'), hint: t('settings.accentFixedHint') },
      ]} />
    <Show when={props.theme === 'custom'}>
      <ChoiceGroup<CustomScheme> label={t('settings.customScheme')} value={effectiveCustomScheme()}
        onChange={scheme => { saveCustomScheme(scheme); props.onTheme('custom'); }}
        options={schemes.map(value => ({ value, label: labels[value]() }))} />
      <CustomColorEditor colors={props.colors} apply={colors => props.onTheme('custom', colors)} />
    </Show>
    <SettingsGroup><SelectRow anchor="language" label={t('settings.language')} value={locale()} onChange={value => void setLocale(value as Locale)}>
      <For each={LOCALES}>{language => <option value={language.code}>{language.native}</option>}</For>
    </SelectRow></SettingsGroup>
  </>;
}
