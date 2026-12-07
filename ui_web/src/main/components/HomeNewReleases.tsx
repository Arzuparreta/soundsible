import { onMount } from 'solid-js';
import { createNewReleases, releaseDestination } from '../lib/newReleases';
import { userKey } from '../../lib/session';
import NewReleasesRail from './NewReleasesRail';
import { MusicLink } from './MusicLinks';

/** Taste-profile New Releases rail rendered lazily on the Library Home page. */
export default function HomeNewReleases() {
  const { items, load, subscribe } = createNewReleases(() => userKey('home-new-releases'));

  onMount(() => {
    void load();
    subscribe();
  });

  return <NewReleasesRail items={items()} renderCard={(item, card) => (
    <MusicLink class={card.class} path={releaseDestination(item)} label={item.title}>{card.children}</MusicLink>
  )} />;
}
