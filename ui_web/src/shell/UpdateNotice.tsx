import { createSignal, onCleanup, onMount, Show } from 'solid-js';
import { request } from '../lib/http';
import { t } from '../lib/i18n';
import { ActionRow, ExternalLinkRow, SettingRow, SettingsGroup } from './SettingsRows';

/** `GET /api/updates`; see `shared/updates.py`. */
export interface UpdateStatus {
  current: string;
  latest: string | null;
  notes_url: string | null;
  available: boolean;
  can_apply: boolean;
  reason: 'unsupported' | 'modified' | null;
  error: { version: string; message: string } | null;
  /** The manual steps for this kind of installation. */
  guide: string;
  /** The engine is still asking GitHub: its answer is not in `latest` yet. */
  checking: boolean;
  /** `false` when the engine never asks GitHub. Absent on older engines. */
  enabled?: boolean;
  /** The engine's last attempt to reach GitHub failed. */
  check_failed?: boolean;
}

const POLL_MS = 3000;
/** How long to wait for the engine's own check after it has just started. */
const CHECK_TRIES = 10;
/** npm ci and the Python requirements on a slow board, with room to spare. */
const GIVE_UP_MS = 15 * 60_000;

function release(value: string): number[] | null {
  const match = /^v?(\d+)\.(\d+)\.(\d+)$/.exec(value.trim());
  return match ? match.slice(1).map(Number) : null;
}

/** True when `candidate` is a later release than `current`. Prereleases are neither. */
export function isNewerRelease(candidate: string, current: string): boolean {
  const a = release(candidate), b = release(current);
  if (!a || !b) return false;
  for (let i = 0; i < 3; i++) if (a[i] !== b[i]) return a[i] > b[i];
  return false;
}

/**
 * A newer Soundsible release, and **Check for updates**.
 *
 * The station's admin (`admin`) is offered the station's update: installed from
 * here when the engine can do it itself, otherwise a link to the manual steps.
 * A native app passes its own version (`appVersion`), and a newer release is a
 * link to its download. Anyone else sees nothing: there is nothing they could do.
 */
export function UpdateNotice(props: { admin: boolean; appVersion?: string }) {
  const [status, setStatus] = createSignal<UpdateStatus | null>(null);
  const [installing, setInstalling] = createSignal(false);
  const [failed, setFailed] = createSignal(false);
  /** What pressing **Check for updates** has done so far. */
  const [check, setCheck] = createSignal<'idle' | 'checking' | 'done' | 'failed'>('idle');
  let timer: ReturnType<typeof setTimeout> | undefined;
  onCleanup(() => clearTimeout(timer));

  /** Show `next`, and ask again until the engine has GitHub's answer. */
  const settle = (next: UpdateStatus, tries = CHECK_TRIES): Promise<void> => {
    setStatus(next);
    if (!next.checking || tries <= 1) return Promise.resolve();
    return new Promise((resolve) => {
      timer = setTimeout(() => resolve(request<UpdateStatus>('/api/updates').then((again) => settle(again, tries - 1))), POLL_MS);
    });
  };
  const load = () => request<UpdateStatus>('/api/updates').then((next) => settle(next)).catch(() => {});
  onMount(() => void load());

  const checkNow = async () => {
    setCheck('checking');
    try {
      await settle(await request<UpdateStatus>('/api/updates/check', { method: 'POST' }));
      setCheck(status()?.check_failed || status()?.checking ? 'failed' : 'done');
    } catch {
      setCheck('failed');
    }
  };

  /** The engine restarts under us: wait until it answers with the new version. */
  const waitFor = (version: string, started: number) => {
    timer = setTimeout(async () => {
      try {
        const next = await request<UpdateStatus>('/api/updates', { timeoutMs: POLL_MS });
        if (next.current === version) return location.reload();
        if (next.error) {
          setStatus(next);
          return setInstalling(false);
        }
      } catch {
        // Restarting: nothing answers for a while.
      }
      if (Date.now() - started < GIVE_UP_MS) waitFor(version, started);
      else {
        setInstalling(false);
        setFailed(true);
      }
    }, POLL_MS);
  };

  const install = async () => {
    setInstalling(true);
    setFailed(false);
    try {
      const answer = await request<{ version: string }>('/api/updates/apply', { method: 'POST', timeoutMs: 150_000 });
      waitFor(answer.version, Date.now());
    } catch {
      setInstalling(false);
      setFailed(true);
      void load();
    }
  };

  const station = () => (props.admin && status()?.available ? status() : null);
  const app = () => {
    const current = status();
    return props.appVersion && current?.latest && isNewerRelease(current.latest, props.appVersion) ? current : null;
  };
  const hint = (current: UpdateStatus) => {
    if (installing()) return undefined;
    if (failed() || current.error) return t('updates.failed', { version: current.error?.version ?? current.latest ?? '' });
    if (current.reason) return t(`updates.${current.reason}`);
    return undefined;
  };

  /** The answer to a press of **Check for updates**, once nothing newer is shown. */
  const checkHint = () => {
    if (check() === 'failed') return t('updates.checkFailed');
    if (check() === 'done' && !station() && !app()) return t('updates.upToDate');
    return undefined;
  };
  const shown = () => {
    const current = status();
    return current && current.enabled !== false && (props.admin || props.appVersion) ? current : null;
  };

  return (
    <Show when={shown()}>
      {(current) => (
        <SettingsGroup label={t('updates.title')}>
          <Show when={station()}>
            {(own) => (
              <>
                <SettingRow label={t('updates.available', { version: own().latest ?? '' })} hint={hint(own())} />
                <Show when={own().can_apply} fallback={<ExternalLinkRow href={own().guide} label={t('updates.howTo')} />}>
                  <ActionRow
                    label={installing() ? t('updates.installing') : t('updates.install')}
                    disabled={installing()}
                    onClick={() => void install()}
                  />
                </Show>
              </>
            )}
          </Show>
          <Show when={app()}>
            {(own) => <SettingRow label={t('updates.app', { version: own().latest ?? '' })} />}
          </Show>
          <Show when={(station() || app()) && current().notes_url}>
            {(url) => <ExternalLinkRow href={url()} label={t('updates.notes')} />}
          </Show>
          <ActionRow
            anchor="check-updates"
            label={check() === 'checking' ? t('updates.checking') : t('updates.check')}
            hint={checkHint()}
            disabled={check() === 'checking' || installing()}
            onClick={() => void checkNow()}
          />
        </SettingsGroup>
      )}
    </Show>
  );
}
