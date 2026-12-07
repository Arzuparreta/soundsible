import { actions } from '../../stores';
import type { Track } from '../../types/music';
import { openTrackMetadataEditor } from './metadataEditorView';
import { playerPlatform } from '../../lib/playerPlatform';

/** Web writes retain the collection store's lifetime and refresh semantics. */
export function openMetadataEditor(track: Track): void {
  const native = playerPlatform();
  if (native) return native.editMetadata?.(track);
  openTrackMetadataEditor(track, {
    update: values => actions.updateTrackMetadata(track.id, values),
    upload: file => actions.uploadTrackCover(track.id, file),
    remove: () => actions.clearTrackCover(track.id),
  });
}
