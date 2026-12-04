import { createEffect, createMemo, createSignal, createUniqueId, on, onCleanup, Show } from 'solid-js';
import { DEFAULT_CUSTOM_COLORS, normalizeHex } from '../boot/customColors.js';
import { ColorControl, Control, RangeControl, TextControl } from '../design/Control';
import { resolvedCustomPalette, staticAppearance, setPreviewingCustomColors, type CustomColors } from '../lib/colorPreferences';
import { hexToPolar, polarToHex, wrapHue, type PolarColor } from '../lib/oklch';
import { t } from '../lib/i18n';
import { LockIcon, UnlockIcon } from './icons';
import { SettingsGroup } from './SettingsRows';
import styles from './AppearanceSettingsView.module.css';

type ColorRole = keyof CustomColors;
type PolarPair = Record<ColorRole, PolarColor>;
interface Edit { colors: CustomColors; polar: PolarPair }

const asPolar = (colors: CustomColors): PolarPair => ({
  canvas: hexToPolar(colors.canvas), accent: hexToPolar(colors.accent),
});
const samePair = (a: CustomColors, b: CustomColors) => a.canvas === b.canvas && a.accent === b.accent;
const rotation = ({ canvas, accent }: PolarPair) => wrapHue(accent.hue - canvas.hue);
const rotate = (color: PolarColor, hue: number): PolarColor => {
  if (color.chroma >= 0.0001) return { ...color, hue: wrapHue(hue) };
  // Exact black and white need a little room in sRGB for hue to be visible.
  return { lightness: Math.max(0.12, Math.min(0.96, color.lightness)), chroma: 0.075, hue: wrapHue(hue) };
};

function ColorField(props: { label: string; value: string; reset: number; update: (value: string) => void }) {
  const id = createUniqueId();
  const [draft, setDraft] = createSignal<string>();
  const [invalid, setInvalid] = createSignal(false);
  createEffect(on(() => props.value, value => {
    if (normalizeHex(draft()) === value) return;
    setDraft(undefined);
    setInvalid(false);
  }, { defer: true }));
  createEffect(on(() => props.reset, () => {
    setDraft(undefined);
    setInvalid(false);
  }, { defer: true }));

  function commit(value = draft()) {
    if (value === undefined) return;
    const color = normalizeHex(value);
    setInvalid(!color);
    if (color) {
      props.update(color);
      setDraft(undefined);
    }
  }

  return <div class={styles.field}>
    <div class={styles.controls}>
      <ColorControl class={styles.swatch} value={props.value} aria-label={t('settings.colorPicker', { label: props.label })}
        onChange={event => commit(event.currentTarget.value)} />
      <TextControl class={styles.hex} value={draft() ?? props.value} spellcheck={false}
        aria-label={`${props.label} (HEX)`} aria-invalid={invalid() || undefined}
        aria-describedby={invalid() ? id : undefined} autocomplete="off" autocapitalize="off"
        onInput={event => {
          const value = event.currentTarget.value;
          setDraft(value);
          setInvalid(false);
          const hex = normalizeHex(value);
          if (hex && value.trim().replace(/^#/, '').length === 6) props.update(hex);
        }}
        onBlur={() => commit()} onKeyDown={event => {
          if (event.key === 'Enter') { event.preventDefault(); commit(); }
          if (event.key === 'Escape') { setDraft(undefined); setInvalid(false); }
        }} />
    </div>
    <Show when={invalid()}><span class={styles.error} id={id} role="alert">{t('settings.colorInvalid')}</span></Show>
  </div>;
}

const showAccent = (color: PolarColor, index: number) =>
  polarToHex(index === 3 ? { ...color, chroma: color.chroma * 0.64 } : color);

const harmony = [
  { offset: 0, label: 'settings.harmonySame' },
  { offset: 30, label: 'settings.harmonyAdjacent' },
  { offset: 330, label: 'settings.harmonyAdjacent' },
  { offset: 180, label: 'settings.harmonyComplement' },
  { offset: 0, label: 'settings.harmonyCurrent' },
] as const;

export function CustomColorEditor(props: { colors: CustomColors; apply: (colors: CustomColors) => void }) {
  const [polar, setPolar] = createSignal(asPolar(props.colors));
  const [draft, setDraft] = createSignal<Edit>();
  const [linked, setLinked] = createSignal(false);
  const [candidate, setCandidate] = createSignal(4);
  const [relationship, setRelationship] = createSignal(rotation(polar()));
  const [originalOffset, setOriginalOffset] = createSignal(relationship());
  const [reset, setReset] = createSignal(0);
  const [announcement, setAnnouncement] = createSignal('');
  const colors = () => draft()?.colors ?? props.colors;
  const working = () => draft()?.polar ?? polar();
  const offset = (index: number) => index === 4 ? originalOffset() : harmony[index].offset;
  let committed = props.colors;
  let pending: Edit | undefined;
  let frame = 0;
  let dragging = false;
  let superseded = false;
  let pendingCandidate: number | undefined;
  const appearance = createMemo(() => {
    staticAppearance();
    return resolvedCustomPalette(colors()).tokens;
  });

  setPreviewingCustomColors(true);
  onCleanup(() => {
    cancelAnimationFrame(frame);
    setPreviewingCustomColors(false);
  });

  function cancelPreview() {
    cancelAnimationFrame(frame);
    frame = 0;
    pending = undefined;
    pendingCandidate = undefined;
    setDraft(undefined);
  }
  function changeRelationship(pair: PolarPair) {
    const current = rotation(pair);
    setRelationship(current);
    setOriginalOffset(current);
    setCandidate(4);
  }

  createEffect(on(() => ({ canvas: props.colors.canvas, accent: props.colors.accent }), colors => {
    if (samePair(colors, committed)) return;
    committed = colors;
    superseded = dragging;
    cancelPreview();
    const next = asPolar(colors);
    setPolar(next);
    changeRelationship(next);
    setReset(value => value + 1);
  }));

  function apply(edit: Edit) {
    committed = edit.colors;
    setPolar(edit.polar);
    cancelPreview();
    if (!samePair(props.colors, edit.colors)) {
      if (linked()) setAnnouncement(t('settings.colorPairValue', edit.colors));
      props.apply(edit.colors);
    }
  }

  function beginSlider() {
    dragging = true;
    superseded = false;
  }
  function slide(role: ColorRole, value: number) {
    if (superseded) return;
    const start = polar();
    let next: PolarPair;
    if (role === 'accent' && linked()) {
      pendingCandidate = value;
      next = { ...start, accent: rotate(start.accent, start.canvas.hue + offset(value)) };
    } else {
      next = { ...start, [role]: rotate(start[role], value) };
      if (role === 'canvas' && linked()) next.accent = rotate(start.accent, value + relationship());
    }
    const pair = { ...props.colors, [role]: polarToHex(next[role]) };
    if (linked()) pair.accent = showAccent(next.accent, pendingCandidate ?? candidate());
    pending = { polar: next, colors: pair };
    if (!frame) frame = requestAnimationFrame(() => { frame = 0; setDraft(pending); });
  }
  function finishSlider() {
    dragging = false;
    if (superseded) { superseded = false; return; }
    if (!pending) return;
    if (pendingCandidate !== undefined) {
      setCandidate(pendingCandidate);
      setRelationship(offset(pendingCandidate));
    }
    apply(pending);
  }
  function exact(role: ColorRole, hex: string) {
    if (hex === props.colors[role]) return;
    const next = { ...polar(), [role]: hexToPolar(hex) };
    const pair = { ...props.colors, [role]: hex };
    if (linked() && role === 'canvas') {
      next.accent = rotate(next.accent, next.canvas.hue + relationship());
      pair.accent = showAccent(next.accent, candidate());
    } else {
      changeRelationship(next);
    }
    apply({ colors: pair, polar: next });
  }

  function resetPair() {
    const next = asPolar(DEFAULT_CUSTOM_COLORS);
    changeRelationship(next);
    apply({ colors: DEFAULT_CUSTOM_COLORS, polar: next });
    setReset(value => value + 1);
  }
  function toggleLink() {
    // Unlocking starts from the visible seed, including a muted complement.
    if (linked()) setPolar(asPolar(props.colors));
    else changeRelationship(polar());
    setLinked(value => !value);
  }
  const currentCandidate = () => draft() ? pendingCandidate ?? candidate() : candidate();
  const controls = (role: ColorRole, label: string) => {
    const id = createUniqueId();
    const linkedAccent = () => role === 'accent' && linked();
    const value = () => linkedAccent() ? currentCandidate() : Math.round(working()[role].hue) % 360;
    return <div class={styles.color}>
      <label class={styles.label} for={id}>{label}</label>
      <RangeControl id={id} class={styles.range} min={0} max={linkedAccent() ? 4 : 359} step={1} value={value()}
        aria-valuetext={linkedAccent()
          ? `${t(harmony[value()].label)} · ${colors()[role]}`
          : `${value()}° · ${colors()[role]}`}
        onPointerDown={beginSlider} onKeyDown={beginSlider}
        onPointerCancel={() => { dragging = false; superseded = false; cancelPreview(); }}
        onBlur={finishSlider}
        onInput={event => slide(role, event.currentTarget.valueAsNumber)} onChange={finishSlider} />
      <ColorField label={label} value={props.colors[role]} reset={reset()} update={value => exact(role, value)} />
    </div>;
  };

  return <SettingsGroup label={t('settings.customColors')}>
    <div class={styles.editor}>
      <div class={styles.preview} aria-label={t('settings.colorPreview')} role="img"
        style={{
          '--sample-base': appearance()['bg-base'], '--sample-accent': appearance().accent,
          '--sample-on-accent': appearance()['ink-on-accent'],
        }}>
        <span aria-hidden="true">Aa</span>
      </div>
      <div class={styles.tools}>
        <Control class={styles.action} aria-pressed={linked()} onClick={toggleLink}>
          <Show when={linked()} fallback={<UnlockIcon />}><LockIcon /></Show>
          {t('settings.linkColors')}
        </Control>
        <Control class={styles.action} onClick={resetPair}>{t('settings.resetColors')}</Control>
      </div>
      <div class={styles.fields}>
        {controls('canvas', t('settings.canvasColor'))}
        {controls('accent', t('settings.accentColor'))}
      </div>
      <output class={styles.announcement} aria-live="polite">{announcement()}</output>
    </div>
  </SettingsGroup>;
}
