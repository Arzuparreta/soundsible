import { createMemo, createResource, createSignal, For, Show } from 'solid-js';
import { A } from '@solidjs/router';
import { Chip, ChipGroup } from '../../design/ChipGroup';
import { mediaCard, MediaCardContent } from '../../design/MediaCard';
import { Rail } from '../../design/Rail';
import { sectionLayout } from '../../design/Section';
import { registerPrimaryScroll } from '../../lib/scrollHistory';
import { reselectPrimaryTab } from '../../lib/tabNavigation';
import { EmptyState } from '../../shell/EmptyState';
import { SearchField } from '../../shell/SearchField';
import { ViewHeader } from '../../shell/ViewHeader';
import { classicApi } from '../api';
import { ct } from '../i18n';

export default function Composers() {
  const [query, setQuery] = createSignal('');
  const [epoch, setEpoch] = createSignal('');
  const [popularOnly, setPopularOnly] = createSignal(false);

  const [data] = createResource(
    () => ({ epoch: epoch() || undefined, popular: popularOnly() }),
    (opts) => classicApi.composers(opts),
  );

  const epochOptions = createMemo(() => [
    { value: '', label: ct('home.allEpochs') },
    ...(data()?.epochs || []).map((ep) => ({ value: ep, label: ep })),
  ]);

  const filtered = createMemo(() => {
    const q = query().trim().toLowerCase();
    const list = data()?.composers || [];
    if (!q) return list;
    return list.filter(
      (c) =>
        c.name.toLowerCase().includes(q)
        || c.short_name.toLowerCase().includes(q)
        || c.epoch.toLowerCase().includes(q),
    );
  });

  return (
    <div class="view">
      <ViewHeader
        title={ct('composers.title')}
        onTitleTap={() => reselectPrimaryTab('/composers')}
        field={
          <SearchField
            value={query()}
            placeholder={ct('composers.filterPlaceholder')}
            onInput={setQuery}
          />
        }
        filters={
          <div style={{ display: 'flex', 'flex-wrap': 'wrap', gap: 'var(--space-xs)', 'align-items': 'center' }}>
            <Chip pressed={popularOnly()} onClick={() => setPopularOnly(!popularOnly())}>
              {ct('composers.popularOnly')}
            </Chip>
            <Show when={(data()?.epochs || []).length > 0}>
              <ChipGroup
                label={ct('home.epochs')}
                options={epochOptions()}
                value={epoch()}
                onChange={setEpoch}
              />
            </Show>
          </div>
        }
      />

      <div
        class={sectionLayout.stack}
        style={{
          flex: '1 1 auto',
          'min-height': 0,
          'overflow-y': 'auto',
          padding: 'var(--space-md) var(--gutter) var(--space-2xl)',
        }}
        ref={(el) => registerPrimaryScroll(el)}
        data-primary-scroll
      >
        <Show
          when={filtered().length > 0}
          fallback={
            <EmptyState compact>
              {data.loading ? ct('app.loading') : ct('composers.empty')}
            </EmptyState>
          }
        >
          <Rail expanded>
            <For each={filtered()}>
              {(composer) => (
                <A href={`/composer/${encodeURIComponent(composer.id)}`} class={mediaCard.card}>
                  <MediaCardContent
                    round
                    title={composer.name}
                    subtitle={composer.epoch}
                    note={
                      composer.birth_year
                        ? `${composer.birth_year}–${composer.death_year ?? ''}`
                        : undefined
                    }
                    cover={composer.portrait_url}
                    seed={composer.id}
                  />
                </A>
              )}
            </For>
          </Rail>
        </Show>
      </div>
    </div>
  );
}
