import type { RouteSectionProps } from '@solidjs/router';
import Shell from '../shell/Shell';
import { ShellProvider } from '../shell/productConfig';
import { soundsibleProductConfig } from './components/soundsibleProduct';

export default function SoundsibleShell(props: RouteSectionProps) {
  return (
    <ShellProvider config={soundsibleProductConfig}>
      <Shell {...props} />
    </ShellProvider>
  );
}
