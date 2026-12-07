import type { ShellBrandConfig } from '../shell/productConfig';
import { ct } from './i18n';

/** Soundsible Classic's name and icon, on the login screen and in the shell. */
export const classicBrand: ShellBrandConfig = {
  name: () => ct('app.title'),
  wordmark: () => ct('app.title'),
  iconSrc: `${import.meta.env.BASE_URL}icons/classic-icon.svg`,
};
