import { useNavigate } from '@solidjs/router';
import { MigrateView } from './MigrateView';
import { playerPlatform } from '../../lib/playerPlatform';

export default function Migrate() {
  const navigate = useNavigate();
  const native = playerPlatform();
  return <MigrateView onOpenPlaylists={() => navigate('/playlists')}
    available={native ? () => native.clientAlbums() === undefined : undefined}
    stationAddress={native ? () => new URL('/migrate', native.origin()).href : undefined}
    chooseUpload={native?.chooseImport} />;
}
