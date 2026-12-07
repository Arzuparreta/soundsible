import { createResource, createSignal, For, Show } from 'solid-js';
import { A, useNavigate } from '@solidjs/router';
import Button from '../../design/Button';
import { ChipGroup } from '../../design/ChipGroup';
import { PlayIcon, ShuffleIcon } from '../../design/icons';
import { ListRow } from '../../design/ListRow';
import { mediaCard, MediaCardContent } from '../../design/MediaCard';
import { Notice } from '../../design/Notice';
import { Rail } from '../../design/Rail';
import { Section, sectionLayout } from '../../design/Section';
import { Tag } from '../../design/Tag';
import { registerPrimaryScroll } from '../../lib/scrollHistory';
import { reselectPrimaryTab } from '../../lib/tabNavigation';
import { EmptyState } from '../../shell/EmptyState';
import { ViewHeader } from '../../shell/ViewHeader';
import { classicApi } from '../api';
import { ct } from '../i18n';
import { startClassicRadio } from '../playback';

export default function Home() {
  const navigate = useNavigate();
  const [selectedEpoch, setSelectedEpoch] = createSignal<string>('');
  const [radioBusy, setRadioBusy] = createSignal(false);

  const [data, { refetch }] = createResource(selectedEpoch, async (epoch) => {
    return classicApi.home(epoch || undefined);
  });

  const epochOptions = () => [
    { value: '', label: ct('home.allEpochs') },
    ...(data()?.epochs || []).map((ep) => ({ value: ep, label: ep })),
  ];

  const handleEpochRadio = async () => {
    const epoch = selectedEpoch() || data()?.epochs?.[0] || '';
    if (!epoch && !(data()?.epochs?.length)) return;
    setRadioBusy(true);
    try {
      await startClassicRadio({
        epoch: selectedEpoch() || undefined,
        label: selectedEpoch() || ct('home.epochRadio'),
      });
    } finally {
      setRadioBusy(false);
    }
  };

  return (
    <div class="view">
      <ViewHeader
        title={ct('nav.home')}
        onTitleTap={() => reselectPrimaryTab('/')}
        actions={
          <div style={{ display: 'flex', gap: 'var(--space-xs)', 'flex-wrap': 'wrap' }}>
            <Button variant="secondary" size="sm" onClick={() => navigate('/search')}>
              {ct('home.openSearch')}
            </Button>
            <Button variant="ghost" size="sm" onClick={() => navigate('/library?tab=import')}>
              {ct('home.openImport')}
            </Button>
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
        <Notice tone="info" title={ct('home.heading')}>
          {ct('home.subheading')}
        </Notice>

        <Show when={data.error}>
          <EmptyState tone="danger" compact>
            <span>{ct('app.errorLoad')}</span>
            <Button variant="secondary" size="sm" onClick={() => void refetch()}>
              {ct('app.retry')}
            </Button>
          </EmptyState>
        </Show>

        <Show when={data()}>
          {(home) => (
            <>
              <Show when={home().epochs.length > 0}>
                <Section
                  title={ct('home.epochs')}
                  action={
                    <Button
                      size="sm"
                      variant="secondary"
                      disabled={radioBusy()}
                      onClick={() => void handleEpochRadio()}
                    >
                      <ShuffleIcon size={16} />
                      <span>
                        {selectedEpoch()
                          ? ct('home.startEpochRadio', { epoch: selectedEpoch() })
                          : ct('home.epochRadio')}
                      </span>
                    </Button>
                  }
                >
                  <ChipGroup
                    label={ct('home.epochs')}
                    options={epochOptions()}
                    value={selectedEpoch()}
                    onChange={(next) => setSelectedEpoch(next)}
                  />
                </Section>
              </Show>

              <Show when={home().recent_history.length > 0}>
                <Section title={ct('home.continueListening')}>
                  <Rail>
                    <For each={home().recent_history}>
                      {(item) => (
                        <A href={`/work/${encodeURIComponent(item.work_id)}`} class={mediaCard.card}>
                          <MediaCardContent
                            title={item.title || item.work_id}
                            subtitle={item.composer_name || undefined}
                            note={item.performers_summary || undefined}
                            cover={item.cover}
                            seed={item.work_id}
                          />
                        </A>
                      )}
                    </For>
                  </Rail>
                </Section>
              </Show>

              <Show when={home().composers.length > 0}>
                <Section title={ct('home.featuredComposers')}>
                  <Rail>
                    <For each={home().composers}>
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

              <Show when={home().recommended_works.length > 0}>
                <Section title={ct('home.recommendedWorks')}>
                  <div class={sectionLayout.rows}>
                    <For each={home().recommended_works}>
                      {(work) => {
                        const sub = [
                          work.composer?.name,
                          work.catalogue_number,
                          work.key,
                          work.year ? String(work.year) : '',
                        ]
                          .filter(Boolean)
                          .join(' · ');
                        const mvtCount = work.movements?.length || 1;
                        return (
                          <ListRow
                            artwork={false}
                            title={work.display_title || work.title}
                            subtitle={sub || undefined}
                            badge={
                              <Tag tone="accent">
                                {mvtCount > 1
                                  ? ct('home.movementsCount', { count: mvtCount })
                                  : ct('home.singleMovement')}
                              </Tag>
                            }
                            trailing={<PlayIcon size={16} />}
                            onActivate={() => navigate(`/work/${encodeURIComponent(work.id)}`)}
                          />
                        );
                      }}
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
