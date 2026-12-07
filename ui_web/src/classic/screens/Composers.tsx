import { useSearchParams } from '@solidjs/router';
import { createMemo, createResource, createSignal, For, Show } from 'solid-js';
import { Chip, ChipGroup } from '../../design/ChipGroup';
import { Rail, railLayout } from '../../design/Rail';
import { SkeletonCards } from '../../design/Skeleton';
import { Cluster } from '../../design/Stack';
import { reselectPrimaryTab } from '../../lib/tabNavigation';
import { EmptyState, LoadFailed } from '../../shell/EmptyState';
import { Page } from '../../shell/Page';
import { SearchField } from '../../shell/SearchField';
import { ViewHeader } from '../../shell/ViewHeader';
import { classicApi } from '../api';
import { ComposerCard } from '../components';
import { ct } from '../i18n';
import { epochLabel } from '../labels';

function fold(text: string): string {
  return text.normalize('NFKD').replace(/[̀-ͯ]/g, '').toLowerCase();
}

/** Every composer of the catalogue, by period, in order of importance or of birth. */
export default function Composers() {
  const [params, setParams] = useSearchParams();
  const [query, setQuery] = createSignal('');
  const epoch = () => (Array.isArray(params.epoch) ? params.epoch[0] : params.epoch) || '';
  const chronological = () => params.order === 'chronological';

  const [data, { refetch }] = createResource(
    () => ({ epoch: epoch() || undefined, order: chronological() ? 'chronological' as const : 'featured' as const }),
    (opts) => classicApi.composers(opts),
  );

  const epochOptions = createMemo(() => [
    { value: '', label: ct('composers.allPeriods') },
    ...(data.latest?.epochs || []).map((value) => ({ value, label: epochLabel(value) })),
  ]);

  const shown = createMemo(() => {
    const q = fold(query().trim());
    const list = data.latest?.composers || [];
    if (!q) return list;
    return list.filter((c) => fold(`${c.name} ${c.short_name} ${(c.aliases || []).join(' ')}`).includes(q));
  });

  return (
    <Page body ready={() => !data.loading} header={
      <ViewHeader
        title={ct('composers.title')}
        onTitleTap={() => reselectPrimaryTab('/composers')}
        field={<SearchField value={query()} placeholder={ct('composers.filterPlaceholder')} onInput={setQuery} />}
        filters={
          <Cluster gap="xs">
            <ChipGroup label={ct('composers.period')} options={epochOptions()} value={epoch()}
              onChange={(next) => setParams({ epoch: next || undefined }, { replace: true })} />
            <Chip pressed={chronological()}
              onClick={() => setParams({ order: chronological() ? undefined : 'chronological' }, { replace: true })}>
              {ct('composers.chronological')}
            </Chip>
          </Cluster>
        }
      />
    }>
      <Show when={!data.error} fallback={<LoadFailed onRetry={() => void refetch()} />}>
        <Show when={data.latest} fallback={<SkeletonCards shape="round" class={railLayout.grid} decorative />}>
          <Show when={shown().length > 0} fallback={<EmptyState compact>{ct('composers.empty')}</EmptyState>}>
            <Rail expanded>
              <For each={shown()}>{(composer) => <ComposerCard composer={composer} />}</For>
            </Rail>
          </Show>
        </Show>
      </Show>
    </Page>
  );
}
