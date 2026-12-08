import { Show, createSignal, splitProps, type JSX, type ParentProps } from 'solid-js';
import Button from '../design/Button';
import { BrandIcon } from './BrandIcon';
import { t } from '../lib/i18n';
import { login } from '../lib/session';
import { AccessibilityButton } from './AccessibilityButton';
import type { ShellBrandConfig } from './productConfig';
import styles from './Login.module.css';

function EyeIcon(shown: boolean) {
  return (
    <svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true">
      {shown ? (
        <>
          <path d="M3 3l18 18" />
          <path d="M10.6 6.2A9.7 9.7 0 0 1 12 6c6.4 0 10 6 10 6a17 17 0 0 1-3.3 3.9M6.3 7.8A17 17 0 0 0 2 12s3.6 6 10 6a9.6 9.6 0 0 0 3.3-.6" />
        </>
      ) : (
        <>
          <path d="M2 12s3.6-7 10-7 10 7 10 7-3.6 7-10 7-10-7-10-7z" />
          <circle cx="12" cy="12" r="3" />
        </>
      )}
    </svg>
  );
}

/**
 * Shown instead of the app shell whenever the engine says a session is required
 * and we do not have one. Deliberately the whole screen: nothing behind it is
 * meaningful until we know whose library to load.
 */
export default function Login(props: ParentProps<{ authenticate?: typeof performLogin; brand?: ShellBrandConfig }> = {}) {
  const [password, setPassword] = createSignal('');
  const [showPw, setShowPw] = createSignal(false);
  const [error, setError] = createSignal('');
  const [busy, setBusy] = createSignal(false);

  const submit = async (e: SubmitEvent & { currentTarget: HTMLFormElement }) => {
    e.preventDefault();
    if (busy()) return;
    setError('');
    setBusy(true);
    try {
      const credentials = new FormData(e.currentTarget);
      await (props.authenticate ?? performLogin)(
        String(credentials.get('username') ?? '').trim(),
        String(credentials.get('password') ?? ''),
      );
    } catch {
      setError(t('login.failed'));
      setPassword('');
    } finally {
      setBusy(false);
    }
  };

  return (
    <SessionScreen title={props.brand?.name() ?? t('login.title')} description={t('login.blurb')} iconSrc={props.brand?.iconSrc}>
        <SessionForm onSubmit={submit}>
          <SessionField label={t('login.username')}>
            <SessionInput
              id="login-username"
              name="username"
              type="text"
              autocomplete="username"
              autocapitalize="none"
              spellcheck={false}
              required
            />
          </SessionField>

          <div class={styles.field}>
            <label class={styles.label} for="login-password">
              {t('login.password')}
            </label>
            <div class={styles.inputRow}>
              <input
                id="login-password"
                name="password"
                class={styles.input}
                type={showPw() ? 'text' : 'password'}
                autocomplete="current-password"
                value={password()}
                onInput={(e) => setPassword(e.currentTarget.value)}
                required
              />
              <button
                type="button"
                class={styles.toggle}
                aria-pressed={showPw()}
                aria-label={showPw() ? t('password.hide') : t('password.show')}
                onClick={() => setShowPw(!showPw())}
              >
                {EyeIcon(showPw())}
              </button>
            </div>
          </div>

          <SessionError message={error()} />

          <Button class={styles.submit} type="submit" disabled={busy()}>
            {busy() ? t('login.signingIn') : t('login.signIn')}
          </Button>
        </SessionForm>
        {props.children}
    </SessionScreen>
  );
}

async function performLogin(username: string, password: string): Promise<void> {
  await login(username, password);
  // Reload so every store starts clean for the account that just signed in.
  window.location.reload();
}

export function SessionScreen(props: ParentProps<{ title: string; description?: string; iconSrc?: string }>) {
  return (
    <div class={styles.screen}>
      <div class={styles.card}>
        <AccessibilityButton class={styles.accessibilityButton} />
        <div class={styles.brand}>
          <BrandIcon class={styles.mark} src={props.iconSrc} />
          <h1 class={styles.title}>{props.title}</h1>
          <Show when={props.description}><p class={styles.blurb}>{props.description}</p></Show>
        </div>
        {props.children}
      </div>
    </div>
  );
}

/*
 * The parts of the sign-in form, for every screen that asks for an account, a
 * station or a pairing code, so they all read and behave as one form.
 */

/** A column of fields and buttons with the form's spacing. */
export function SessionForm(props: JSX.FormHTMLAttributes<HTMLFormElement>) {
  const [local, rest] = splitProps(props, ['class']);
  return <form {...rest} class={local.class ? `${styles.form} ${local.class}` : styles.form} />;
}

/** A labelled field: the label wraps its control. */
export function SessionField(props: ParentProps<{ label: string }>) {
  return (
    <label class={styles.field}>
      <span class={styles.label}>{props.label}</span>
      {props.children}
    </label>
  );
}

export function SessionInput(props: JSX.InputHTMLAttributes<HTMLInputElement>) {
  return <input {...props} class={styles.input} />;
}

/** A line under the fields that explains them. */
export function SessionHint(props: ParentProps) {
  return <p class={styles.blurb}>{props.children}</p>;
}

/** What went wrong, announced; nothing while there is no message. */
export function SessionError(props: { message: string | null | undefined | false }) {
  return (
    <Show when={props.message}>
      {(message) => <p class={styles.error} role="alert">{message()}</p>}
    </Show>
  );
}
