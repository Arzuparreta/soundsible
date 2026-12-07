import { A } from '@solidjs/router';
import { createResource, For, Show } from 'solid-js';
import { ActionButton, ActionBar } from '../../design/ActionButton';
import { PlayIcon, ShuffleIcon } from '../../design/icons';
import { Rail, railLayout } from '../../design/Rail';
import { Section, sectionLayout, SkeletonSection } from '../../design/Section';
import { SkeletonCards, SkeletonRegion, SkeletonRows } from '../../design/Skeleton';
import { t } from '../../lib/i18n';
import { reselectPrimaryTab } from '../../lib/tabNavigation';
import { LoadFailed } from '../../shell/EmptyState';
import { Page } from '../../shell/Page';
import { ViewHeader } from '../../shell/ViewHeader';
import { classicApi } from '../api';
import { ComposerCard, HistoryCard, PeriodCard, WorkRow } from '../components';
import { ct } from '../i18n';
import { isPending, playProgramme, radioId, startClassicRadio } from '../playback';

/** Where a listener starts: what they were listening to, the periods of music
 * history, the works everyone should hear, and the composers to begin with. */
export default function Home() {
  const [data, { refetch }] = createResource(() => classicApi.home());

  const playEssentials = () => {
    const works = data()?.essential_works ?? [];
    void playProgramme(works.map((work) => ({ work })), { id: 'classic-essentials', label: ct('home.essentialWorks') });
  };

  return (
    <Page body ready={() => !data.loading} header={
      <ViewHeader title={t('nav.home')} onTitleTap={() => reselectPrimaryTab('/')} />
    }>
      <Show when={!data.error} fallback={<LoadFailed onRetry={() => void refetch()} />}>
        <Show when={data()} fallback={
          <SkeletonRegion>
            <SkeletonSection><SkeletonCards layout="rail" class={railLayout.rail} decorative /></SkeletonSection>
            <SkeletonSection><SkeletonRows variant="media" count={6} decorative /></SkeletonSection>
          </SkeletonRegion>
        }>
          {(home) => (
            <>
              <Show when={home().recent_history.length > 0}>
                <Section title={ct('home.continueListening')}>
                  <Rail>
                    <For each={home().recent_history}>{(entry) => <HistoryCard entry={entry} />}</For>
                  </Rail>
                </Section>
              </Show>

              <Section title={ct('home.essentialWorks')} note={ct('home.essentialWorksNote')}>
                <ActionBar>
                  <ActionButton tone="primary" icon={<PlayIcon size={18} />} label={ct('home.playEssentials')}
                    busy={isPending('classic-essentials')} onClick={playEssentials} />
                  <ActionButton icon={<ShuffleIcon size={18} />} label={ct('actions.radio')}
                    busy={isPending(radioId({}))} onClick={() => void startClassicRadio({ label: ct('actions.radio') })} />
                </ActionBar>
                <div class={sectionLayout.rows}>
                  <For each={home().essential_works.slice(0, 12)}>{(work) => <WorkRow work={work} />}</For>
                </div>
              </Section>

              <Show when={home().periods.length > 0}>
                <Section title={ct('home.periods')} note={ct('home.periodsNote')}>
                  <Rail>
                    <For each={home().periods}>{(period) => <PeriodCard period={period} />}</For>
                  </Rail>
                </Section>
              </Show>

              <Show when={home().composers.length > 0}>
                <Section title={ct('home.composers')}
                  action={<A class={sectionLayout.action} href="/composers">{ct('home.allComposers')}</A>}>
                  <Rail>
                    <For each={home().composers}>{(composer) => <ComposerCard composer={composer} />}</For>
                  </Rail>
                </Section>
              </Show>

              <Show when={home().essential_works.length > 12}>
                <Section title={ct('home.moreEssentials')}>
                  <div class={sectionLayout.rows}>
                    <For each={home().essential_works.slice(12)}>{(work) => <WorkRow work={work} />}</For>
                  </div>
                </Section>
              </Show>
            </>
          )}
        </Show>
      </Show>
    </Page>
  );
}
