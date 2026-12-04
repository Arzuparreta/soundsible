import { createMemo, createSignal, createUniqueId, For, Show } from 'solid-js';
import { DEFAULT_CUSTOM_COLORS, normalizeHex } from '../boot/customColors.js';
import { ColorControl, Control, RangeControl, TextControl } from '../design/Control';
import { resolveTheme, saveCustomScheme, staticAppearance, type CustomColors } from '../lib/colorPreferences';
import { t } from '../lib/i18n';
import { hexToPolar, polarToHex, wrapHue, type PolarColor } from '../lib/oklch';
import { SwitchRow } from './SettingsRows';
import styles from './AppearanceSettingsView.module.css';

const roles = [
  { key: 'canvas', label: 'settings.canvasColor' },
  { key: 'accent', label: 'settings.accentColor' },
] as const;
type Role = keyof CustomColors;
type Color = PolarColor & { hex: string };
type Pair = Record<Role, Color>;
const linkKey = 'soundsible:link-custom-colors';

const fromHex = (hex: string): Color => {
  const polar = hexToPolar(hex);
  return { ...polar, hue: Math.round(polar.hue), hex };
};
const fromPair = ({ canvas, accent }: CustomColors): Pair => ({ canvas: fromHex(canvas), accent: fromHex(accent) });
const toPair = ({ canvas, accent }: Pair): CustomColors => ({ canvas: canvas.hex, accent: accent.hex });
const pairKey = ({ canvas, accent }: CustomColors) => canvas + accent;
const withHue = (color: Color, hue: number): Color => {
  const next = color.chroma >= 0.0001 ? { ...color, hue } : {
    lightness: Math.max(0.13, Math.min(0.95, color.lightness)),
    chroma: 0.075,
    hue,
  };
  return { ...next, hex: polarToHex(next) };
};

function HexField(props: { label: string; value: string; revision: number; update: (value: string) => void }) {
  const hint = createUniqueId();
  const source = () => props.revision + props.value;
  const [edit, setEdit] = createSignal<{ source: string; text: string }>();
  const [invalid, setInvalid] = createSignal<string>();
  const draft = () => edit()?.source === source() ? edit()?.text : undefined;
  const hasError = () => invalid() !== undefined && invalid() === draft();
  function commit() {
    const value = draft();
    if (value === undefined) return;
    const hex = normalizeHex(value);
    if (!hex) { setInvalid(value); return; }
    props.update(hex);
    setEdit(undefined);
    setInvalid(undefined);
  }
  return <div class={styles.exact}>
    <ColorControl class={styles.swatch} value={props.value}
      aria-label={t('settings.colorPicker', { label: props.label })}
      onChange={event => props.update(event.currentTarget.value)} />
    <TextControl class={styles.hex} value={draft() ?? props.value} spellcheck={false} maxlength={7}
      aria-label={`${props.label} (HEX)`} aria-invalid={hasError() || undefined} aria-describedby={hasError() ? hint : undefined}
      autocomplete="off" autocapitalize="off"
      onInput={event => {
        setInvalid(undefined);
        setEdit({ source: source(), text: event.currentTarget.value });
      }}
      onBlur={commit} onKeyDown={event => {
        if (event.key === 'Enter') { event.preventDefault(); commit(); }
        if (event.key === 'Escape') setEdit(undefined);
      }} />
    <Show when={hasError()}><span class={styles.error} role="alert" id={hint}>{t('settings.colorInvalid')}</span></Show>
  </div>;
}

function readLink() {
  try { return localStorage.getItem(linkKey) === '1'; } catch { return false; }
}

export function CustomColorEditor(props: { colors: CustomColors; apply: (colors?: CustomColors) => void }) {
  const [linked, setLinked] = createSignal(readLink());
  const [revision, resetFields] = createSignal(0);
  const [committed, setCommitted] = createSignal<{ key: string; pair: Pair }>();
  const [pending, setPending] = createSignal<{ key: string; pair: Pair }>();
  const saved = createMemo(() => committed()?.key === pairKey(props.colors)
    ? committed()!.pair : fromPair(props.colors));
  const draft = () => pending()?.key === pairKey(props.colors) ? pending()?.pair : undefined;
  const pair = () => draft() ?? saved();
  const dark = () => (staticAppearance()?.scheme ?? resolveTheme('custom', props.colors)) === 'dark';

  function toggleScheme() {
    saveCustomScheme(dark() ? 'light' : 'dark');
    props.apply();
  }

  function toggleLink() {
    const enabled = setLinked(!linked());
    try { localStorage.setItem(linkKey, enabled ? '1' : '0'); } catch { /* Session preference. */ }
  }

  function replace(role: Role, color: Color) {
    const start = saved();
    const delta = color.hue - start[role].hue;
    const entries = roles.map(({ key }) => [
      key,
      key === role ? color : linked() && delta ? withHue(start[key], wrapHue(start[key].hue + delta)) : start[key],
    ] as const);
    return Object.fromEntries(entries) as Pair;
  }

  function apply(next: Pair) {
    const colors = toPair(next);
    setCommitted({ key: pairKey(colors), pair: next });
    setPending(undefined);
    props.apply(colors);
  }

  function reset() {
    resetFields(previous => previous + 1);
    apply(fromPair(DEFAULT_CUSTOM_COLORS));
  }

  return <div class={styles.editor}>
    <div class={styles.colors}>
      <For each={roles}>{({ key, label }) => (
        <div class={styles.color}>
          <div class={styles.colorHeader}>
            <span class={styles.label}>{t(label)}</span>
            <HexField label={t(label)} value={pair()[key].hex} revision={revision()} update={hex => apply(replace(key, fromHex(hex)))} />
          </div>
          <RangeControl class={styles.range} aria-label={t(label)}
            aria-valuetext={pair()[key].hex}
            min={0} max={360} step={1} value={pair()[key].hue}
            onInput={event => setPending({
              key: pairKey(props.colors),
              pair: replace(key, withHue(saved()[key], event.currentTarget.valueAsNumber)),
            })}
            onChange={() => { const next = draft(); if (next) apply(next); }}
            onPointerCancel={() => setPending(undefined)} />
        </div>
      )}</For>
    </div>
    <div class={styles.options}>
      <SwitchRow label={t('settings.linkColors')} hint={t('settings.linkColorsHint')} checked={linked()} onChange={toggleLink} />
      <SwitchRow label={t('settings.customScheme')} hint={t('settings.customSchemeHint')} checked={dark()} onChange={toggleScheme} />
      <Control class={styles.reset} onClick={reset}>{t('settings.resetColors')}</Control>
    </div>
  </div>;
}
