import { useNavigate, useParams } from '@solidjs/router';
import { createResource, For, Show } from 'solid-js';
import { Section, sectionLayout } from '../../design/Section';
import { t } from '../../lib/i18n';
import { navigateBackOr } from '../../lib/scrollHistory';
import { EmptyState } from '../../shell/EmptyState';
import { EntityHero, EntityMenuCover } from '../../shell/EntityHero';
import { EntityBody, EntityPage } from '../../shell/EntityPage';
import { openPerformerMenu } from '../actions';
import { classicApi } from '../api';
import { BookmarkToggle, OptionsAction, RecordingRow } from '../components';
import { ct } from '../i18n';
import { roleLabel } from '../labels';

/** A conductor, a soloist, an orchestra: the recordings of theirs Classic has met. */
export default function Performer() {
  const params = useParams<{ id: string }>();
  const navigate = useNavigate();
  const go = (path: string) => navigate(path);
  const performerId = () => decodeURIComponent(params.id || '');
  const [performer, { refetch }] = createResource(performerId, (id) => classicApi.performer(id));

  return (
    <EntityPage value={performer.latest} loading={performer.loading && !performer.latest} failed={Boolean(performer.error)}
      onRetry={() => void refetch()} round>
      {(p) => {
        const openMenu = () => openPerformerMenu(p(), go, { onPerformerPage: true });
        const appearances = () => (p().appearances || []).filter((item) => item.work);
        return (
          <>
            <EntityHero
              name={p().name}
              kind={roleLabel(p().role)}
              back={() => navigateBackOr(navigate, '/')}
              backLabel={t('common.back')}
              art={<EntityMenuCover round name={p().name} onOpen={openMenu} />}
              openMenu={openMenu}
              meta={[p().instrument ?? '', appearances().length ? ct('performer.recordingCount', { count: appearances().length }) : '']}
              actions={<>
                <BookmarkToggle kind="performer" item={p()} />
                <OptionsAction onOpen={openMenu} />
              </>}
            />
            <EntityBody>
              <Section title={ct('performer.recordings')} note={ct('performer.recordingsNote')}>
                <Show when={appearances().length > 0} fallback={<EmptyState compact>{ct('performer.noRecordings')}</EmptyState>}>
                  <div class={sectionLayout.rows}>
                    <For each={appearances()}>{(item) => <RecordingRow work={item.work!} recording={item.recording} />}</For>
                  </div>
                </Show>
              </Section>
            </EntityBody>
          </>
        );
      }}
    </EntityPage>
  );
}
