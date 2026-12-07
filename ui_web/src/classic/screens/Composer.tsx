import { createResource, createSignal, For, Show } from 'solid-js';
import { useNavigate, useParams } from '@solidjs/router';
import { ActionButton } from '../../design/ActionButton';
import { menuIcons, PlayIcon, ShuffleIcon } from '../../design/icons';
import { ListRow } from '../../design/ListRow';
import { Section, sectionLayout } from '../../design/Section';
import { Tag } from '../../design/Tag';
import { registerPrimaryScroll } from '../../lib/scrollHistory';
import { toast } from '../../lib/toast';
import { EmptyState } from '../../shell/EmptyState';
import { EntityHero, entityLayout, EntityMenuCover } from '../../shell/EntityHero';
import { classicApi } from '../api';
import { ct } from '../i18n';
import { startClassicRadio } from '../playback';

export default function Composer() {
  const params = useParams<{ id: string }>();
  const navigate = useNavigate();
  const [saving, setSaving] = createSignal(false);
  const [radioBusy, setRadioBusy] = createSignal(false);

  const composerId = () => decodeURIComponent(params.id || '');
  const [composer] = createResource(composerId, (id) => classicApi.composer(id, true));
  const [library, { refetch: refetchLibrary }] = createResource(() => classicApi.library());

  const isSaved = () => Boolean(library()?.composers?.some((c) => c.id === composerId()));

  const toggleSave = async () => {
    const c = composer();
    if (!c) return;
    setSaving(true);
    try {
      if (isSaved()) await classicApi.removeLibraryItem('composer', c.id);
      else await classicApi.saveLibraryItem('composer', c);
      await refetchLibrary();
    } catch {
      toast.error(ct('app.errorLoad'));
    } finally {
      setSaving(false);
    }
  };

  const handleRadio = async () => {
    const c = composer();
    if (!c) return;
    setRadioBusy(true);
    try {
      await startClassicRadio({ composerId: c.id, label: c.name });
    } finally {
      setRadioBusy(false);
    }
  };

  return (
    <div
      class={entityLayout.page}
      ref={(el) => registerPrimaryScroll(el)}
      data-primary-scroll
    >
      <Show
        when={composer()}
        fallback={
          <div class={entityLayout.body}>
            <EmptyState compact tone={composer.error ? 'danger' : 'neutral'}>
              {composer.error ? ct('app.errorLoad') : ct('app.loading')}
            </EmptyState>
          </div>
        }
      >
        {(c) => (
          <>
            <EntityHero
              name={c().name}
              kind={ct('composers.title')}
              back={() => window.history.back()}
              backLabel={ct('work.back')}
              art={<EntityMenuCover round name={c().name} cover={c().portrait_url ?? undefined} />}
              meta={[
                c().epoch,
                c().country ?? '',
                c().birth_year ? `${c().birth_year}–${c().death_year ?? ''}` : '',
              ]}
              actions={
                <>
                  <ActionButton
                    tone="primary"
                    icon={<ShuffleIcon size={18} />}
                    label={ct('composers.startRadio')}
                    busy={radioBusy()}
                    onClick={() => void handleRadio()}
                  />
                  <ActionButton
                    icon={isSaved() ? menuIcons.check() : menuIcons.save()}
                    label={isSaved() ? ct('composers.savedComposer') : ct('composers.saveComposer')}
                    busy={saving()}
                    onClick={() => void toggleSave()}
                  />
                </>
              }
            />

            <div class={`${entityLayout.body} ${sectionLayout.stack}`}>
              <Show when={c().description}>
                <p style={{ margin: 0, color: 'var(--ink-secondary)', 'font-size': 'var(--text-body)', 'line-height': 1.5 }}>
                  {c().description}
                </p>
              </Show>

              <Section title={ct('composers.worksHeading')}>
                <Show
                  when={(c().works || []).length > 0}
                  fallback={<EmptyState compact>{ct('work.noInterpretations')}</EmptyState>}
                >
                  <div class={sectionLayout.rows}>
                    <For each={c().works || []}>
                      {(work) => {
                        const sub = [work.catalogue_number, work.key, work.genre, work.year ? String(work.year) : '']
                          .filter(Boolean)
                          .join(' · ');
                        const mvts = work.movements?.length || 1;
                        return (
                          <ListRow
                            artwork={false}
                            title={work.display_title || work.title}
                            subtitle={sub || undefined}
                            badge={
                              <Tag tone="accent">
                                {mvts > 1
                                  ? ct('home.movementsCount', { count: mvts })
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
                </Show>
              </Section>
            </div>
          </>
        )}
      </Show>
    </div>
  );
}
