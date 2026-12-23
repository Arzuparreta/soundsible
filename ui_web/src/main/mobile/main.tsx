import { installWebViewCompat } from './compat';
installWebViewCompat();

import { createComponent } from 'solid-js';
import { render } from 'solid-js/web';
import AndroidRoot, { appMode } from './AndroidRoot';
import { nativeBuildInfo } from './platform';
import { installPageVisibility } from '../../lib/pageVisibility';
import { initLocale, registerProductStrings } from '../../lib/i18n';
import { mainProductStrings } from '../i18n';
import { createNativeAppearance } from './appearance';
import { createNativeFeedback } from './feedback';
import '../../boot/fonts';
import '../../styles/tokens.css';
import '../../styles/app.css';

// The pairing and server screens are Soundsible's and show before sign-in.
registerProductStrings(mainProductStrings);

const stopPageVisibility = installPageVisibility();
if (import.meta.hot) import.meta.hot.dispose(stopPageVisibility);

// Evidence for the native instrumentation smoke; never includes account data.
export const nativeAppearance = createNativeAppearance();
export const nativeFeedback = createNativeFeedback();
async function start() {
  await Promise.all([initLocale(), window.__SOUNDSIBLE_BOOT__?.stylesReady]);
  const [info, mode] = await Promise.all([nativeBuildInfo(), appMode.state()]);
  const root = document.getElementById('app');
  if (!root) throw new Error('#app mount point missing');
  root.dataset.nativeApplication = info.applicationId;
  root.dataset.nativeVersion = info.version;
  root.dataset.nativeBuild = info.build;
  root.dataset.nativeRevision = __ANDROID_SOURCE_REVISION__;
  render(() => createComponent(AndroidRoot, { initial: mode, installation: { appearance: nativeAppearance, feedback: nativeFeedback } }), root);
}
void start().catch(() => window.__SOUNDSIBLE_BOOT__?.fail());
