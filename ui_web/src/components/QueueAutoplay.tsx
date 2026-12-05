import { Show } from 'solid-js';
import Button from '../design/Button';
import { ProgressRing } from '../design/ProgressRing';
import { continuationKind } from '../lib/continuation';
import { contextMenuPopup, openContextMenu } from '../lib/contextMenu';
import { t } from '../lib/i18n';
import { isPendingEntry } from '../lib/playbackQueue';
import { hasPlayerFeature } from '../lib/playerPlatform';
import { isPodcastTrack } from '../lib/track';
import { player } from '../stores/player';
import type { MenuAction } from './ActionMenu';
import { ChevronDownIcon, CloseIcon, menuIcons, SimilarMusicIcon } from './icons';
import styles from './QueueAutoplay.module.css';

export function QueueAutoplay() {
  const playback = () => player().playback;
  const choice = () => playback().continuation;
  const kind = () => continuationKind(choice(), playback().autoplayEnabled);
  const local = () => !player().remote && hasPlayerFeature('autoplay');
  const current = () => playback().queue[playback().index];
  const visible = () => {
    const track = playback().currentTrack;
    return track && !isPodcastTrack(track) && (local() || choice());
  };
  const editable = () => local() || (kind() === 'fixed' && player().can('radio.stop'));
  const anchor = () => {
    const selected = choice();
    return selected?.kind === 'fixed' ? selected.seed : null;
  };
  const label = () => t('nowPlaying.autoplay');
  const value = () => {
    if (kind() === 'off') return t('nowPlaying.autoplayOff');
    if (kind() === 'follow') return t('nowPlaying.followQueue');
    const title = anchor()?.title;
    return title ? t('nowPlaying.similarTo', { title }) : t('nowPlaying.autoplayFixed');
  };
  const open = (event: MouseEvent & { currentTarget: HTMLButtonElement }) => {
    const target = player();
    const track = current();
    const seed = anchor();
    const mode = kind();
    const actions: MenuAction[] = [
      { icon: <CloseIcon size={18} />, label: t('nowPlaying.autoplayOff'), checked: mode === 'off',
        onSelect: () => { if (mode !== 'off') target.actions.setContinuation({ kind: 'off' }); } },
    ];
    if (local()) actions.push({
      icon: menuIcons.queue(), label: t('nowPlaying.followQueue'), checked: mode === 'follow',
      onSelect: () => { if (mode !== 'follow') target.actions.setContinuation({ kind: 'follow' }); },
    });
    if (seed) actions.push({
      icon: menuIcons.similarMusic(), label: value(), checked: true, onSelect: () => {},
    });
    if (local() && track && track.id !== seed?.id && !isPendingEntry(track) && !track.unavailable) {
      actions.push({
        icon: menuIcons.similarMusic(), label: t('nowPlaying.autoplayThisSong'), checked: false,
        onSelect: () => target.actions.setContinuation({ kind: 'fixed', queueId: track.queueId }),
      });
    }
    openContextMenu({
      title: contextMenuPopup() === 'dialog' ? label() : undefined,
      ariaLabel: label(),
      actions,
    }, event, event.currentTarget);
  };

  return (
    <Show when={visible()}>
      <Show when={editable()} fallback={
        <span class={styles.status} title={value()}>{label()} · {value()}</span>
      }>
        <Button class={styles.control} size="sm" variant="ghost" data-queue-autoplay
          data-enabled={kind() !== 'off' ? '' : undefined}
          aria-haspopup={contextMenuPopup()} aria-busy={playback().continuationPlanning || undefined}
          aria-label={t('nowPlaying.autoplayStatus', { value: value() })} title={t('nowPlaying.autoplayStatus', { value: value() })} onClick={open}>
          <span class={styles.icon} aria-hidden="true">
            <Show when={!playback().continuationPlanning} fallback={<ProgressRing size={16} />}>
              <SimilarMusicIcon size={18} off={kind() === 'off'} />
            </Show>
          </span>
          {label()}
          <ChevronDownIcon size={14} />
        </Button>
      </Show>
    </Show>
  );
}
