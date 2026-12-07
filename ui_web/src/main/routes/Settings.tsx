import SettingsRoute from '../../shell/SettingsRoute';
import { soundsibleSettingsConfig } from '../components/SettingsSections';

export default function Settings() {
  return <SettingsRoute settings={soundsibleSettingsConfig} />;
}
