import { HashRouter, Route, type RouteSectionProps } from '@solidjs/router';
import { onCleanup, onMount } from 'solid-js';
import { registerProductStrings } from '../lib/i18n';
import { asyncPage } from '../shell/AsyncPage';
import { ShellProvider } from '../shell/productConfig';
import Shell from '../shell/Shell';
import { disposeStore, initStore } from '../stores';
import { classicApi, setDeveloperTracesEnabled, setPreferOriginalTitles } from './api';
import { classicProductConfig } from './classicProduct';
import { classicProductStrings, ct } from './i18n';
import { configureClassicNavigation } from './navigation';

registerProductStrings(classicProductStrings);
configureClassicNavigation();

const Home = asyncPage(() => import('./screens/Home'), () => ct('nav.home'));
const Composers = asyncPage(() => import('./screens/Composers'), () => ct('nav.composers'));
const Composer = asyncPage(() => import('./screens/Composer'), () => ct('composers.title'));
const Work = asyncPage(() => import('./screens/Work'), () => ct('composers.worksHeading'));
const Recording = asyncPage(() => import('./screens/Recording'), () => ct('recording.title'));
const Performer = asyncPage(() => import('./screens/Performer'), () => ct('performer.title'));
const Search = asyncPage(() => import('./screens/Search'), () => ct('nav.search'));
const Library = asyncPage(() => import('./screens/Library'), () => ct('nav.library'));
const ClassicSettings = asyncPage(() => import('./screens/ClassicSettings'), () => ct('nav.settings'));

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
  });

  return (
    <HashRouter root={ClassicShell}>
      <Route path="/" component={Home} />
      <Route path="/composers" component={Composers} />
      <Route path="/composer/:id" component={Composer} />
      <Route path="/work/:id" component={Work} />
      <Route path="/recording/:id" component={Recording} />
      <Route path="/performer/:id" component={Performer} />
      <Route path="/search" component={Search} />
      <Route path="/library" component={Library} />
      <Route path="/settings/:section?" component={ClassicSettings} />
      <Route path="*" component={Home} />
    </HashRouter>
  );
}
