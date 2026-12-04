import { createMemo } from 'solid-js';
import { performerNames } from '../lib/musicLinks';
import { mobileListLayout } from '../lib/listLayout';
import { ArtistLinks, MusicLink } from './MusicLinks';
import styles from '../design/MediaRow.module.css';
import { MusicListRowView, type MusicListRowViewProps } from './MusicListRowView';
import { songStatus } from '../lib/songStatus';
import { player } from '../stores/player';
export type MusicListRowProps = MusicListRowViewProps & { arrangingDownload?: boolean };
/** Browser account adapter; the visual row is shared with the native catalogue. */
export function MusicListRow(props: MusicListRowProps) {
  const song = songStatus(() => props.entry?.keys ?? []);
  const progress = () => {
    const active = props.downloadProgress === undefined && props.entry ? song.downloadProgress : props.downloadProgress;
    return active !== undefined ? active : props.arrangingDownload && song.holding !== 'owned' ? null : undefined;
  };
  const credit = createMemo(() => props.music && props.music.linkable !== false
    ? performerNames(props.music).join(', ') || props.subtitle : props.subtitle);
  return <MusicListRowView {...props}
    titleLink={(label, content) => <MusicLink path={props.titlePath!} class={styles.main} label={label}
      onMenu={props.onMenu}>{content}</MusicLink>}
    linkedCredit={!mobileListLayout() && props.music && <ArtistLinks music={props.music} fallback={props.subtitle} />}
    subtitle={credit()} playbackTrack={player().playback.currentTrack}
    downloadProgress={progress()}
    favourite={props.favourite ?? Boolean(props.entry && song.favourite)} />;
}
