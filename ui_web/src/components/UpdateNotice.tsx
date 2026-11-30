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
 * A newer Soundsible release, and nothing at all when there is none.
 *
 * The station's admin (`admin`) is offered the station's update: installed from
 * here when the engine can do it itself, otherwise a link to the manual steps.
 * A native app passes its own version (`appVersion`), and a newer release is a
 * link to its download.
 */
export function UpdateNotice(props: { admin: boolean; appVersion?: string }) {
  const [status, setStatus] = createSignal<UpdateStatus | null>(null);
  const [installing, setInstalling] = createSignal(false);
  const [failed, setFailed] = createSignal(false);
  let timer: ReturnType<typeof setTimeout> | undefined;
  onCleanup(() => clearTimeout(timer));

  const load = (tries = CHECK_TRIES) =>
    request<UpdateStatus>('/api/updates').then((next) => {
      setStatus(next);
      if (next.checking && tries > 1) timer = setTimeout(() => void load(tries - 1), POLL_MS);
    }, () => {});
  onMount(() => void load());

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

  return (
    <Show when={station() ?? app()}>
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
          <Show when={current().notes_url}>
            {(url) => <ExternalLinkRow href={url()} label={t('updates.notes')} />}
          </Show>
        </SettingsGroup>
      )}
    </Show>
  );
}
