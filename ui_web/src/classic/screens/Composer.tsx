import { useNavigate, useParams } from '@solidjs/router';
import { createEffect, createMemo, createResource, createSignal, For, on, Show } from 'solid-js';
import { ActionButton } from '../../design/ActionButton';
import Button from '../../design/Button';
import { ChipGroup } from '../../design/ChipGroup';
import { PlayIcon, SimilarMusicIcon } from '../../design/icons';
import { Section, sectionLayout } from '../../design/Section';
import { SkeletonRows } from '../../design/Skeleton';
import { t } from '../../lib/i18n';
import { navigateBackOr } from '../../lib/scrollHistory';
import { EmptyState, LoadFailed } from '../../shell/EmptyState';
import { EntityHero, EntityMenuCover } from '../../shell/EntityHero';
import { EntityBody, EntityPage } from '../../shell/EntityPage';
import { openComposerMenu } from '../actions';
import { classicApi } from '../api';
import { BookmarkToggle, OptionsAction, WorkRow } from '../components';
import { ct } from '../i18n';
import { epochLabel, genreLabel, lifespan } from '../labels';
import { isPending, playProgramme, radioId, startClassicRadio } from '../playback';
import type { ClassicComposer, ClassicWork } from '../types';
import styles from './ClassicScreens.module.css';

const PAGE = 60;

/** Every work of a composer, a genre at a time, a page at a time. */
function AllWorks(props: { composer: ClassicComposer }) {
  const [genre, setGenre] = createSignal('');
  const [works, setWorks] = createSignal<ClassicWork[]>([]);
  const [total, setTotal] = createSignal(0);
  const [loading, setLoading] = createSignal(false);
  const [failed, setFailed] = createSignal(false);
  let request = 0;

  const load = async (offset: number) => {
    const token = ++request;
    setLoading(true);
    setFailed(false);
    try {
      const page = await classicApi.composerWorks(props.composer.id, { genre: genre() || undefined, offset, limit: PAGE });
      if (token !== request) return;
      setWorks((prev) => (offset === 0 ? page.works : [...prev, ...page.works]));
      setTotal(page.total);
    } catch {
      if (token === request) setFailed(true);
    } finally {
      if (token === request) setLoading(false);
    }
  };
  createEffect(on([() => props.composer.id, genre], () => void load(0)));

  const genres = createMemo(() => [
    { value: '', label: ct('composer.allGenres'), count: props.composer.work_count },
    ...(props.composer.genres || []).map((g) => ({ value: g.genre, label: genreLabel(g.genre), count: g.count })),
  ]);

  return (
    <Section title={ct('composer.allWorks')}>
      <Show when={(props.composer.genres || []).length > 1}>
        <ChipGroup label={ct('composer.genre')} options={genres()} value={genre()} onChange={setGenre} />
      </Show>
      <Show when={!failed()} fallback={<LoadFailed compact onRetry={() => void load(works().length)} />}>
        <div class={sectionLayout.rows}>
          <For each={works()}>{(work) => <WorkRow work={work} composer={false} />}</For>
        </div>
        <Show when={loading()}><SkeletonRows variant="media" count={works().length ? 2 : 6} /></Show>
        <Show when={!loading() && works().length < total()}>
          <Button class={styles.more} variant="secondary" onClick={() => void load(works().length)}>
            {ct('composer.moreWorks', { count: total() - works().length })}
          </Button>
        </Show>
      </Show>
    </Section>
  );
}

export default function Composer() {
  const params = useParams<{ id: string }>();
  const navigate = useNavigate();
  const go = (path: string) => navigate(path);
  const composerId = () => decodeURIComponent(params.id || '');
  const [composer, { refetch }] = createResource(composerId, (id) => classicApi.composer(id, true));

  return (
    <EntityPage value={composer.latest} loading={composer.loading && !composer.latest} failed={Boolean(composer.error)}
      onRetry={() => void refetch()} round>
      {(c) => {
        const essentials = () => c().works || [];
        const openMenu = () => openComposerMenu(c(), go, { onComposerPage: true });
        const playEssentials = () => void playProgramme(essentials().map((work) => ({ work })), {
          id: `classic-composer:${c().id}`,
          label: c().name,
          destination: `/composer/${encodeURIComponent(c().id)}`,
        });
        return (
          <>
            <EntityHero
              name={c().name}
              kind={ct('composer.kind')}
              back={() => navigateBackOr(navigate, '/composers')}
              backLabel={t('common.back')}
              art={<EntityMenuCover round name={c().name} cover={c().portrait_url ?? undefined} onOpen={openMenu} />}
              openMenu={openMenu}
              meta={[
                epochLabel(c().epoch),
                lifespan(c()),
                c().country ?? '',
                c().work_count ? ct('composer.workCount', { count: c().work_count! }) : '',
              ]}
              actions={<>
                <ActionButton tone="primary" icon={<PlayIcon size={16} />} label={t('common.play')}
                  disabled={essentials().length === 0} busy={isPending(`classic-composer:${c().id}`)} onClick={playEssentials} />
                <ActionButton icon={<SimilarMusicIcon size={16} />} label={ct('actions.radio')}
                  busy={isPending(radioId({ composerId: c().id }))}
                  onClick={() => void startClassicRadio({ composerId: c().id, label: c().name })} />
                <BookmarkToggle kind="composer" item={c()} />
                <OptionsAction onOpen={openMenu} />
              </>}
            />
            <EntityBody>
              <Show when={c().description}>
                <p class={styles.description}>{c().description}</p>
              </Show>
              <Section title={ct('composer.essentialWorks')} note={ct('composer.essentialWorksNote')}>
                <Show when={essentials().length > 0} fallback={<EmptyState compact>{ct('composer.noEssentials')}</EmptyState>}>
                  <div class={sectionLayout.rows}>
                    <For each={essentials().slice(0, 10)}>{(work) => <WorkRow work={work} composer={false} />}</For>
                  </div>
                </Show>
              </Section>
              <AllWorks composer={c()} />
            </EntityBody>
          </>
        );
      }}
    </EntityPage>
  );
}
