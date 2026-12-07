import { HashRouter, Route, type RouteSectionProps } from '@solidjs/router';
import { onCleanup, onMount } from 'solid-js';
import { registerProductStrings, t } from '../lib/i18n';
import { asyncPage } from '../shell/AsyncPage';
import { ShellProvider } from '../shell/productConfig';
import Shell from '../shell/Shell';
import { disposeStore, initStore } from '../stores';
import { classicApi, setDeveloperTracesEnabled, setPreferOriginalTitles } from './api';
import { classicProductConfig } from './classicProduct';
import { loadClassicLibrary } from './library';
import { classicProductStrings, ct } from './i18n';
import { configureClassicNavigation } from './navigation';

registerProductStrings(classicProductStrings);
configureClassicNavigation();

const Home = asyncPage(() => import('./screens/Home'), () => t('nav.home'));
const Composers = asyncPage(() => import('./screens/Composers'), () => ct('nav.composers'));
const Composer = asyncPage(() => import('./screens/Composer'), () => ct('composer.kind'));
const Work = asyncPage(() => import('./screens/Work'), () => ct('work.kind'));
const Recording = asyncPage(() => import('./screens/Recording'), () => ct('recording.kind'));
const Performer = asyncPage(() => import('./screens/Performer'), () => ct('performer.kind'));
const Playlist = asyncPage(() => import('./screens/Playlist'), () => ct('playlist.kind'));
const Search = asyncPage(() => import('./screens/Search'), () => ct('nav.search'));
const Library = asyncPage(() => import('./screens/Library'), () => t('nav.library'));
const ClassicSettings = asyncPage(() => import('./screens/ClassicSettings'), () => t('nav.settings'));

function ClassicShell(props: RouteSectionProps) {
  return (
    <ShellProvider config={classicProductConfig}>
      <Shell {...props} />
    </ShellProvider>
  );
}

export default function ClassicAuthenticated() {
  initStore({
    skipLibrarySync: true,
    skipDiscoverWarmup: true,
    disableAutoplay: true,
  });
  onCleanup(disposeStore);
  onMount(() => {
    window.__SOUNDSIBLE_BOOT__?.complete();
    void classicApi
      .preferences()
      .then((prefs) => {
        setPreferOriginalTitles(prefs.title_language_mode === 'original');
        setDeveloperTracesEnabled(Boolean(prefs.developer_traces));
      })
      .catch(() => {});
    void loadClassicLibrary();
  });

  return (
    <HashRouter root={ClassicShell}>
      <Route path="/" component={Home} />
      <Route path="/composers" component={Composers} />
      <Route path="/composer/:id" component={Composer} />
      <Route path="/work/:id" component={Work} />
      <Route path="/recording/:id" component={Recording} />
      <Route path="/performer/:id" component={Performer} />
      <Route path="/playlist/:id" component={Playlist} />
      <Route path="/search" component={Search} />
      <Route path="/library" component={Library} />
      <Route path="/settings/:section?" component={ClassicSettings} />
      <Route path="*" component={Home} />
    </HashRouter>
  );
}
