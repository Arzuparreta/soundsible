import { Show } from 'solid-js';
import { ArtistLinks, MusicLink } from './MusicLinks';
import styles from '../design/MediaRow.module.css';
import { MusicListRowView, type MusicListRowViewProps } from './MusicListRowView';
import { songStatus } from '../lib/songStatus';
import { player } from '../stores/player';
export type MusicListRowProps = MusicListRowViewProps;
/** Browser account adapter; the visual row is shared with the native catalogue. */
export function MusicListRow(props: MusicListRowProps) {
  const song = songStatus(() => props.entry?.keys ?? []);
  return <MusicListRowView {...props}
    titleLink={label => <MusicLink path={props.titlePath!} class={styles.titleButton} label={label}
      onMenu={props.onMenu}><span class={styles.title}>{props.title}</span></MusicLink>}
    subtitleContent={<Show when={props.music} fallback={props.subtitle}>{(music) => <ArtistLinks music={music()} fallback={props.subtitle} />}</Show>} playbackTrack={player().playback.currentTrack}
    download={props.download ?? (props.entry ? song.download : null)}
    favourite={props.favourite ?? Boolean(props.entry && song.favourite)} />;
}
