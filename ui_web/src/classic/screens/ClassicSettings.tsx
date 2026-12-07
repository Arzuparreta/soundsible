import SettingsRoute from '../../shell/SettingsRoute';
import { classicSettingsConfig } from '../classicSettings';

export default function ClassicSettings() {
  return <SettingsRoute settings={classicSettingsConfig} />;
}
