import { createResource, createSignal, For, Show } from 'solid-js';
import { useNavigate, useParams } from '@solidjs/router';
import { ActionButton } from '../../design/ActionButton';
import { menuIcons, PlayIcon } from '../../design/icons';
import { ListRow } from '../../design/ListRow';
import { Section, sectionLayout } from '../../design/Section';
import { Tag } from '../../design/Tag';
import { registerPrimaryScroll } from '../../lib/scrollHistory';
import { toast } from '../../lib/toast';
import { EmptyState } from '../../shell/EmptyState';
import { EntityHero, entityLayout, EntityMenuCover } from '../../shell/EntityHero';
import { classicApi } from '../api';
import { ct } from '../i18n';

export default function Performer() {
  const params = useParams<{ id: string }>();
  const navigate = useNavigate();
  const [saving, setSaving] = createSignal(false);

  const performerId = () => decodeURIComponent(params.id || '');
  const [performer] = createResource(performerId, (id) => classicApi.performer(id));
  const [library, { refetch: refetchLibrary }] = createResource(() => classicApi.library());

  const isSaved = () => Boolean(library()?.performers?.some((p) => p.id === performerId()));

  const toggleSave = async () => {
    const p = performer();
    if (!p) return;
    setSaving(true);
    try {
      if (isSaved()) await classicApi.removeLibraryItem('performer', p.id);
      else await classicApi.saveLibraryItem('performer', p);
      await refetchLibrary();
    } catch {
      toast.error(ct('app.errorLoad'));
    } finally {
      setSaving(false);
    }
  };

  return (
    <div
      class={entityLayout.page}
      ref={(el) => registerPrimaryScroll(el)}
      data-primary-scroll
    >
      <Show
        when={performer()}
        fallback={
          <div class={entityLayout.body}>
            <EmptyState compact tone={performer.error ? 'danger' : 'neutral'}>
              {performer.error ? ct('app.errorLoad') : ct('app.loading')}
            </EmptyState>
          </div>
        }
      >
        {(p) => (
          <>
            <EntityHero
              name={p().name}
              kind={ct('performer.title')}
              back={() => window.history.back()}
              backLabel={ct('work.back')}
              art={<EntityMenuCover round name={p().name} />}
              meta={[p().role, p().instrument ?? '']}
              actions={
                <>
                  <ActionButton
                    icon={isSaved() ? menuIcons.check() : menuIcons.save()}
                    label={isSaved() ? ct('performer.savedPerformer') : ct('performer.savePerformer')}
                    busy={saving()}
                    onClick={() => void toggleSave()}
                  />
                </>
              }
            />

            <div class={`${entityLayout.body} ${sectionLayout.stack}`}>
              <Section title={ct('performer.appearancesHeading')}>
                <Show
                  when={(p().appearances || []).length > 0}
                  fallback={<EmptyState compact>{ct('performer.noAppearances')}</EmptyState>}
                >
                  <div class={sectionLayout.rows}>
                    <For each={p().appearances}>
                      {(app) => (
                        <ListRow
                          seed={app.recording.id}
                          cover={app.recording.cover}
                          title={app.work?.display_title || app.work?.title || app.work_id}
                          subtitle={app.recording.performers_summary}
                          badge={<Tag tone="neutral">{app.recording.year || app.recording.label || app.recording.completeness}</Tag>}
                          trailing={<PlayIcon size={16} />}
                          onActivate={() =>
                            navigate(
                              `/recording/${encodeURIComponent(app.recording.id)}?workId=${encodeURIComponent(app.work_id)}`,
                            )
                          }
                        />
                      )}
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
