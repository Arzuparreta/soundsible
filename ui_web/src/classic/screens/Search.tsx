import { useSearchParams } from '@solidjs/router';
import { createEffect, createSignal, For, on, onCleanup, Show } from 'solid-js';
import { Chip } from '../../design/ChipGroup';
import { Notice } from '../../design/Notice';
import { Rail } from '../../design/Rail';
import { Section, sectionLayout } from '../../design/Section';
import { SkeletonRows } from '../../design/Skeleton';
import { Cluster } from '../../design/Stack';
import { reselectPrimaryTab } from '../../lib/tabNavigation';
import { EmptyState, LoadFailed } from '../../shell/EmptyState';
import { Page } from '../../shell/Page';
import { SearchField } from '../../shell/SearchField';
import { ViewHeader } from '../../shell/ViewHeader';
import { classicApi, type ClassicSearchPayload } from '../api';
import { ComposerCard, PerformerRow, WorkRow } from '../components';
import { ct } from '../i18n';

/** Queries that show what Classic understands: a name, a work, a catalogue number. */
const EXAMPLES = ['Bach BWV 1007', 'Beethoven 7', 'Chopin nocturne', 'Mozart Requiem', 'Dvořák 9', 'Vivaldi'];

/** Below this many works the catalogue probably misses the work, and MusicBrainz is asked too. */
const FEW_WORKS = 3;

function merge(local: ClassicSearchPayload, live: ClassicSearchPayload): ClassicSearchPayload {
  const add = <T extends { id: string }>(a: T[], b: T[]) => [...a, ...b.filter((item) => !a.some((known) => known.id === item.id))];
  return {
    query: local.query,
    composers: add(local.composers, live.composers),
    works: add(local.works, live.works),
    performers: add(local.performers, live.performers),
  };
}

export default function Search() {
  const [params, setParams] = useSearchParams();
  const initial = Array.isArray(params.q) ? params.q[0] : params.q;
  const [query, setQuery] = createSignal(initial || '');
  const [results, setResults] = createSignal<ClassicSearchPayload | null>(null);
  const [loading, setLoading] = createSignal(false);
  const [searchingLive, setSearchingLive] = createSignal(false);
  const [failed, setFailed] = createSignal(false);
  let token = 0;

  const run = (q: string) => {
    const mine = ++token;
    setLoading(true);
    setFailed(false);
    setSearchingLive(false);
    classicApi.search(q)
      .then((local) => {
        if (mine !== token) return;
        setResults(local);
        if (local.works.length >= FEW_WORKS) return;
        setSearchingLive(true);
        return classicApi.search(q, true)
          .then((live) => { if (mine === token) setResults(merge(local, live)); })
          .catch(() => {})
          .finally(() => { if (mine === token) setSearchingLive(false); });
      })
      .catch(() => { if (mine === token) setFailed(true); })
      .finally(() => { if (mine === token) setLoading(false); });
  };

  createEffect(on(query, (value) => {
    const q = value.trim();
    setParams({ q: q || undefined }, { replace: true });
    if (!q) {
      token++;
      setResults(null);
      setLoading(false);
      setSearchingLive(false);
      setFailed(false);
      return;
    }
    const timer = window.setTimeout(() => run(q), 200);
    onCleanup(() => window.clearTimeout(timer));
  }));

  const empty = () => {
    const res = results();
    return Boolean(res && !res.composers.length && !res.works.length && !res.performers.length);
  };

  return (
    <Page body ready={() => !loading()} header={
      <ViewHeader
        title={ct('search.title')}
        onTitleTap={() => reselectPrimaryTab('/search')}
        field={<SearchField global value={query()} placeholder={ct('search.placeholder')} onInput={setQuery} />}
      />
    }>
      <Show when={query().trim()} fallback={
        <Section title={ct('search.tryTitle')} note={ct('search.tryNote')}>
          <Cluster gap="xs">
            <For each={EXAMPLES}>{(example) => <Chip pressed={false} onClick={() => setQuery(example)}>{example}</Chip>}</For>
          </Cluster>
        </Section>
      }>
        <Show when={!failed()} fallback={<LoadFailed onRetry={() => run(query().trim())} />}>
          <Show when={results()} fallback={<SkeletonRows variant="media" count={6} />}>{(res) => (
            <>
              <Show when={searchingLive()}><Notice tone="info">{ct('search.searchingMore')}</Notice></Show>
              <Show when={empty() && !searchingLive() && !loading()}>
                <EmptyState>{ct('search.noResults', { query: query().trim() })}</EmptyState>
              </Show>
              <Show when={res().composers.length > 0}>
                <Section title={ct('search.composers')}>
                  <Rail><For each={res().composers}>{(composer) => <ComposerCard composer={composer} />}</For></Rail>
                </Section>
              </Show>
              <Show when={res().works.length > 0}>
                <Section title={ct('search.works')}>
                  <div class={sectionLayout.rows}>
                    <For each={res().works}>{(work) => <WorkRow work={work} />}</For>
                  </div>
                </Section>
              </Show>
              <Show when={res().performers.length > 0}>
                <Section title={ct('search.performers')}>
                  <div class={sectionLayout.rows}>
                    <For each={res().performers}>{(performer) => <PerformerRow performer={performer} />}</For>
                  </div>
                </Section>
              </Show>
            </>
          )}</Show>
        </Show>
      </Show>
    </Page>
  );
}
