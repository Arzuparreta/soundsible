import type { JSX } from 'solid-js';
import { Control } from '../design/Control';
import { t } from '../lib/i18n';

export function AccessibilityButton(props: { class?: string }): JSX.Element {
  return (
    <Control
      class={props.class}
      aria-label={t('accessibility.open')}
      title={t('accessibility.open')}
      onClick={() => void import('./DisplayPreferences').then((m) => m.openDisplayPreferences())}
    >
      <span aria-hidden="true">Aa</span>
    </Control>
  );
}
