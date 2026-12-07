import { createSignal, createUniqueId, For, Show, type JSX } from 'solid-js';
import type { DiscoveryBrowseItem } from '../../lib/api';
import { t } from '../../lib/i18n';
import { discoveryEntitySubtitle } from '../../lib/searchDiscovery';
import { Rail } from '../../design/Rail';
import { ExpandAction, Section } from '../../design/Section';
import { mediaCard, MediaCardContent } from '../../design/MediaCard';

/** The New releases shelf; the host draws each card's link. */
export default function NewReleasesRail(props: {
  items: DiscoveryBrowseItem[];
  renderCard: (item: DiscoveryBrowseItem, card: { class: string; children: JSX.Element }) => JSX.Element;
}) {
  const [expanded, setExpanded] = createSignal(false);
  const id = createUniqueId();
  const title = () => t('searchHome.newReleases');
  return (
    <Show when={props.items.length > 0}>
      <Section title={title()} action={props.items.length > 2
        ? <ExpandAction open={expanded()} controls={id} section={title()} onToggle={() => setExpanded(prev => !prev)} />
        : undefined}>
        <Rail id={id} expanded={expanded()}>
          <For each={props.items}>
            {item => props.renderCard(item, {
              class: mediaCard.card,
              children: <MediaCardContent title={item.title} cover={item.cover}
                badge={item.is_new ? t('searchHome.badgeNew') : undefined}
                subtitle={discoveryEntitySubtitle(item, false, { showReleaseDate: true }) || undefined} />,
            })}
          </For>
        </Rail>
      </Section>
    </Show>
  );
}
