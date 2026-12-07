import { createEffect, onMount, onCleanup, type Component } from 'solid-js';
import { HashRouter, Route, useLocation, useNavigate } from '@solidjs/router';
import Shell from './app';
import { asyncPage } from './shell/AsyncPage';
import { registerProductStrings, t } from './lib/i18n';
import { mainProductStrings } from './lib/i18n/mainCatalog';
import { configureSoundsibleNavigation } from './components/primaryNavigation';

registerProductStrings(mainProductStrings);
configureSoundsibleNavigation();

const Home = asyncPage(() => import('./routes/Home'), () => t('nav.home'));

const collectionPage = (
  view: 'songs' | 'albums' | 'artists',
  titleKey: 'library.songs' | 'library.albums' | 'library.artists',
) => asyncPage(
  () => import('./routes/Library').then((m) => ({ default: () => <m.default view={view} /> })),
  () => t(titleKey),
);

const bookmarkPage = (kind?: 'album' | 'artist') => asyncPage(
  () => import('./routes/Bookmarks').then((m) => ({ default: () => <m.default kind={kind} /> })),
  () => t(kind === 'album' ? 'savedEntities.albums' : kind === 'artist' ? 'savedEntities.artists' : 'savedEntities.title'),
);

const Songs = collectionPage('songs', 'library.songs');
const Albums = collectionPage('albums', 'library.albums');
const Artists = collectionPage('artists', 'library.artists');
const Bookmarks = bookmarkPage();
const BookmarksAlbums = bookmarkPage('album');
const BookmarksArtists = bookmarkPage('artist');

const Favourites = asyncPage(() => import('./routes/Favourites'), () => t('favourites.title'));
const Settings = asyncPage(() => import('./routes/Settings'), () => t('settings.title'));
const Search = asyncPage(() => import('./routes/Search'), () => t('nav.search'));
const Playlists = asyncPage(() => import('./routes/Playlists'), () => t('playlists.title'));
const PlaylistDetail = asyncPage(() => import('./routes/PlaylistDetail'), () => t('playlists.title'));
const Podcasts = asyncPage(() => import('./routes/Podcasts'), () => t('nav.podcasts'));
const PodcastShow = asyncPage(() => import('./routes/PodcastShow'), () => t('nav.podcasts'));
const Downloads = asyncPage(() => import('./routes/Downloads'), () => t('downloads.title'));
const Migrate = asyncPage(() => import('./routes/Migrate'), () => t('migrate.title'));
const Artist = asyncPage(() => import('./routes/Artist'), () => t('library.artists'));
const Album = asyncPage(() => import('./routes/Album'), () => t('library.albums'));
const TvApprove = asyncPage(() => import('./routes/TvApprove'), () => t('tvApprove.title'));
const Live = asyncPage(() => import('./routes/Live'), () => t('live.title'));
const DesignPreview = asyncPage(() => import('./pages/DesignPreview'), () => t('common.loading'));
const Placeholder = asyncPage(() =>
  import('./routes/Placeholder').then((m) => ({ default: () => <m.Placeholder title={t('placeholder.notFoundTitle')} blurb={t('placeholder.notFoundBlurb')} /> })),
  () => t('placeholder.notFoundTitle'),
);
import { initStore, disposeStore } from './stores';
import { hasPlayerFeature } from './lib/playerPlatform';

function DiscoverRedirect() {
  const navigate = useNavigate();
  onMount(() => navigate('/search', { replace: true }));
  return <Search />;
}

function LegacyLibraryRedirect() {
  const navigate = useNavigate();
  const location = useLocation();
  createEffect(() => {
    const params = new URLSearchParams(location.search);
    const views = params.getAll('view');
    params.delete('view');
    const view = views.length === 1 ? views[0] : '';
    const path = view === 'songs' || view === 'albums' || view === 'artists' ? `/${view}` : '/';
    const query = params.toString();
    navigate(query ? `${path}?${query}` : path, { replace: true });
  });
  return null;
}

export function PlayerRoutes(props: { live?: Component } = {}) {
  return (
    <HashRouter root={Shell}>
      <Route path="/" component={Home} />
      <Route path="/songs" component={Songs} />
      <Route path="/albums" component={Albums} />
      <Route path="/artists" component={Artists} />
      <Route path="/library" component={LegacyLibraryRedirect} />
      <Route path="/favourites" component={Favourites} />
      <Route path="/settings/:section?" component={Settings} />
      <Route path="/playlists" component={Playlists} />
      <Route path="/playlists/:name" component={PlaylistDetail} />
      <Route path="/artist/:name" component={Artist} />
      <Route path="/album/:name" component={Album} />
      {(!import.meta.env.SOUNDSIBLE_DEVICE_LIBRARY || hasPlayerFeature('stationCatalog')) && (
        <>
          <Route path="/bookmarks" component={Bookmarks} />
          <Route path="/bookmarks/albums" component={BookmarksAlbums} />
          <Route path="/bookmarks/artists" component={BookmarksArtists} />
          <Route path="/search" component={Search} />
          <Route path="/discover" component={DiscoverRedirect} />
          <Route path="/import" component={Migrate} />
          <Route path="/tv-approve" component={TvApprove} />
          <Route path="/preview" component={DesignPreview} />
        </>
      )}
      {(!import.meta.env.SOUNDSIBLE_DEVICE_LIBRARY || hasPlayerFeature('podcasts')) && (
        <>
          <Route path="/podcasts" component={Podcasts} />
          <Route path={["/podcasts/feed", "/podcasts/:id"]} component={PodcastShow} />
        </>
      )}
      {(!import.meta.env.SOUNDSIBLE_DEVICE_LIBRARY || hasPlayerFeature('live')) && <Route path="/live" component={props.live ?? Live} />}
      {(!import.meta.env.SOUNDSIBLE_DEVICE_LIBRARY || hasPlayerFeature('downloads')) && <Route path="/downloads" component={Downloads} />}
      <Route path="*" component={Placeholder} />
    </HashRouter>
  );
}

export default function AuthenticatedPlayer() {
  initStore();
  onCleanup(disposeStore);
  onMount(() => window.__SOUNDSIBLE_BOOT__?.complete());
  return <PlayerRoutes />;
}
