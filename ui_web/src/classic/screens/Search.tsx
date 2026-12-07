import { createEffect, createSignal, For, onCleanup, Show } from 'solid-js';
import { A, useNavigate, useSearchParams } from '@solidjs/router';
import { Chip } from '../../design/ChipGroup';
import { PlayIcon } from '../../design/icons';
import { ListRow } from '../../design/ListRow';
import { mediaCard, MediaCardContent } from '../../design/MediaCard';
import { Notice } from '../../design/Notice';
import { Rail } from '../../design/Rail';
import { Section, sectionLayout } from '../../design/Section';
import { Tag } from '../../design/Tag';
import { registerPrimaryScroll } from '../../lib/scrollHistory';
import { reselectPrimaryTab } from '../../lib/tabNavigation';
import { EmptyState } from '../../shell/EmptyState';
import { SearchField } from '../../shell/SearchField';
import { ViewHeader } from '../../shell/ViewHeader';
import { classicApi, type ClassicSearchPayload } from '../api';
import { ct } from '../i18n';

export default function Search() {
  const navigate = useNavigate();
  const [params, setParams] = useSearchParams();
  const initial = Array.isArray(params.q) ? params.q[0] : params.q;
  const [query, setQuery] = createSignal(initial || '');
  const [liveMb, setLiveMb] = createSignal(false);
  const [loading, setLoading] = createSignal(false);
  const [error, setError] = createSignal(false);
  const [results, setResults] = createSignal<ClassicSearchPayload | null>(null);

  let reqToken = 0;

  createEffect(() => {
    const q = query().trim();
    const live = liveMb();
    setParams({ q: q || undefined }, { replace: true });
    if (!q) {
      setResults(null);
      setLoading(false);
      setError(false);
      return;
    }
    const token = ++reqToken;
    setLoading(true);
    setError(false);
    const timer = window.setTimeout(() => {
      void classicApi
        .search(q, live)
        .then((res) => {
          if (token === reqToken) setResults(res);
        })
        .catch(() => {
          if (token === reqToken) setError(true);
        })
        .finally(() => {
          if (token === reqToken) setLoading(false);
        });
    }, 180);
    onCleanup(() => window.clearTimeout(timer));
  });

  const hasResults = () => {
    const res = results();
    if (!res) return false;
    return res.composers.length > 0 || res.works.length > 0 || res.performers.length > 0;
  };

  return (
    <div class="view">
      <ViewHeader
        title={ct('search.title')}
        onTitleTap={() => reselectPrimaryTab('/search')}
        field={
          <SearchField
            global
            value={query()}
            placeholder={ct('search.placeholder')}
            onInput={setQuery}
          />
        }
        filters={
          <Chip pressed={liveMb()} onClick={() => setLiveMb(!liveMb())}>
            {ct('search.liveMb')}
          </Chip>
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
        <Show when={!query().trim()}>
          <Notice tone="info">{ct('search.emptyPrompt')}</Notice>
        </Show>

        <Show when={loading()}>
          <Notice tone="info">{ct('search.searching')}</Notice>
        </Show>

        <Show when={error()}>
          <EmptyState compact tone="danger">{ct('app.errorLoad')}</EmptyState>
        </Show>

        <Show when={results() && !loading() && !hasResults()}>
          <EmptyState compact>
            {ct('search.noResults', { query: query().trim() })}
          </EmptyState>
        </Show>

        <Show when={results()}>
          {(res) => (
            <>
              <Show when={res().composers.length > 0}>
                <Section title={ct('search.composersHeading')}>
                  <Rail>
                    <For each={res().composers}>
                      {(composer) => (
                        <A href={`/composer/${encodeURIComponent(composer.id)}`} class={mediaCard.card}>
                          <MediaCardContent
                            round
                            title={composer.name}
                            subtitle={composer.epoch}
                            cover={composer.portrait_url}
                            seed={composer.id}
                          />
                        </A>
                      )}
                    </For>
                  </Rail>
                </Section>
              </Show>

              <Show when={res().works.length > 0}>
                <Section title={ct('search.worksHeading')}>
                  <div class={sectionLayout.rows}>
                    <For each={res().works}>
                      {(work) => (
                        <ListRow
                          artwork={false}
                          title={work.display_title || work.title}
                          subtitle={[work.composer?.name, work.catalogue_number, work.key].filter(Boolean).join(' · ') || undefined}
                          badge={
                            <Tag tone="accent">
                              {(work.movements?.length || 1) > 1
                                ? ct('home.movementsCount', { count: work.movements.length })
                                : ct('home.singleMovement')}
                            </Tag>
                          }
                          trailing={<PlayIcon size={16} />}
                          onActivate={() => navigate(`/work/${encodeURIComponent(work.id)}`)}
                        />
                      )}
                    </For>
                  </div>
                </Section>
              </Show>

              <Show when={res().performers.length > 0}>
                <Section title={ct('search.performersHeading')}>
                  <div class={sectionLayout.rows}>
                    <For each={res().performers}>
                      {(perf) => (
                        <ListRow
                          round
                          seed={perf.id}
                          title={perf.name}
                          subtitle={perf.instrument || perf.role}
                          onActivate={() => navigate(`/performer/${encodeURIComponent(perf.id)}`)}
                        />
                      )}
                    </For>
                  </div>
                </Section>
              </Show>
            </>
          )}
        </Show>
      </div>
    </div>
  );
}
