import { createSignal, For, onMount, Show } from 'solid-js';
import { confirmDialog } from '../lib/confirm';
import { request } from '../lib/http';
import { t } from '../lib/i18n';
import { toast } from '../lib/toast';
import { ActionRow, ExternalLinkRow, SettingRow, SettingsGroup } from './SettingsRows';

interface StationComponentEntry {
  id: string;
  name: string;
  version: string | null;
  installed: boolean;
  enabled: boolean;
  required: boolean;
  has_data: boolean;
  can_manage: boolean;
}

interface StationComponentsResponse {
  version?: string;
  components?: StationComponentEntry[];
  links?: {
    classic?: string | null;
    main?: string | null;
  };
}

/** C14 cross-app link (only for accounts that use both) & C17 station component controls. */
export function ComponentsNotice(props: {
  admin: boolean;
  crossLink?: { key: 'classic' | 'main'; labelKey: string };
}) {
  const [status, setStatus] = createSignal<StationComponentsResponse | null>(null);
  const [busyId, setBusyId] = createSignal<string | null>(null);
  const crossKey = () => props.crossLink?.key ?? 'classic';
  const crossLabelKey = () => props.crossLink?.labelKey ?? 'components.openClassic';
  const crossUrl = () => status()?.links?.[crossKey()] ?? null;

  const load = () =>
    request<StationComponentsResponse>('/api/components')
      .then((res) => {
        if (res && Array.isArray(res.components)) setStatus(res);
      })
      .catch(() => {});

  onMount(() => {
    void load();
  });

  const runAction = async (id: string, kind: 'install' | 'uninstall' | 'delete_data', name: string) => {
    if (kind === 'delete_data') {
      const confirmed = await confirmDialog({
        title: t('components.deleteData', { name }),
        message: t('components.deleteDataConfirm', { name }),
        confirmLabel: t('components.deleteData', { name }),
        danger: true,
      });
      if (!confirmed) return;
    }
    setBusyId(id);
    try {
      const next = kind === 'delete_data'
        ? await request<StationComponentsResponse>(`/api/components/${encodeURIComponent(id)}/data`, {
            method: 'DELETE',
            body: { confirm: true },
            timeoutMs: 15_000,
          })
        : await request<StationComponentsResponse>(`/api/components/${encodeURIComponent(id)}/${kind}`, {
            method: 'POST',
            timeoutMs: 20_000,
          });
      if (next && Array.isArray(next.components)) setStatus(next);
      toast.success(t('components.updated'));
    } catch {
      toast.error(t('components.actionFailed'));
    } finally {
      setBusyId(null);
    }
  };

  return (
    <Show when={status()}>
      {(current) => (
        <Show when={crossUrl() || props.admin}>
          <SettingsGroup label={t('components.title')}>
            <Show when={crossUrl()}>
              {(url) => <ExternalLinkRow href={url()} label={t(crossLabelKey())} />}
            </Show>
            <Show when={props.admin}>
              <For each={current().components || []}>
                {(entry) => (
                  <>
                    <Show
                      when={entry.can_manage}
                      fallback={
                        <SettingRow
                          label={entry.name}
                          hint={`${t('components.installed')} · ${entry.version || current().version || ''}`}
                        />
                      }
                    >
                      <ActionRow
                        label={
                          entry.installed
                            ? t('components.uninstall', { name: entry.name })
                            : t('components.install', { name: entry.name })
                        }
                        hint={entry.installed ? t('components.installed') : t('components.notInstalled')}
                        disabled={busyId() === entry.id}
                        onClick={() =>
                          void runAction(entry.id, entry.installed ? 'uninstall' : 'install', entry.name)
                        }
                      />
                      <Show when={entry.has_data}>
                        <ActionRow
                          label={t('components.deleteData', { name: entry.name })}
                          danger
                          disabled={busyId() === entry.id}
                          onClick={() => void runAction(entry.id, 'delete_data', entry.name)}
                        />
                      </Show>
                    </Show>
                  </>
                )}
              </For>
            </Show>
          </SettingsGroup>
        </Show>
      )}
    </Show>
  );
}
