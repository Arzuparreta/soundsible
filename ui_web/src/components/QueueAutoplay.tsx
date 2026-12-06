import { Show } from 'solid-js';
import Button from '../design/Button';
import { ProgressRing } from '../design/ProgressRing';
import { t } from '../lib/i18n';
import { hasPlayerFeature } from '../lib/playerPlatform';
import { isAutoplayActive } from '../lib/queueProgram';
import { isPodcastTrack } from '../lib/track';
import { player } from '../stores/player';
import { SimilarMusicIcon } from './icons';
import styles from './QueueAutoplay.module.css';

export function QueueAutoplay() {
  const playback = () => player().playback;
  const visible = () => {
    const track = playback().currentTrack;
    return Boolean(
      track
      && !isPodcastTrack(track)
      && !playback().radio
      && !player().remote
      && hasPlayerFeature('autoplay'),
    );
  };
  const enabled = () => isAutoplayActive(
    { radio: playback().radio, autoplay: playback().autoplayOverride },
    playback().autoplayEnabled,
  );
  const planning = () => !playback().radio && playback().continuationPlanning;
  const accessibleLabel = () => t('nowPlaying.autoplayStatus', {
    value: t(enabled() ? 'nowPlaying.autoplayOn' : 'nowPlaying.autoplayOff'),
  });

  return (
    <Show when={visible()}>
      <Button
        class={styles.control}
        size="sm"
        variant="ghost"
        data-queue-autoplay
        data-enabled={enabled() ? '' : undefined}
        aria-pressed={enabled()}
        aria-busy={planning() || undefined}
        aria-label={accessibleLabel()}
        title={accessibleLabel()}
        onClick={() => player().actions.setSessionAutoplay(!enabled())}
      >
        <span class={styles.icon} aria-hidden="true">
          <Show when={!planning()} fallback={<ProgressRing size={16} />}>
            <SimilarMusicIcon size={18} off={!enabled()} />
          </Show>
        </span>
        {t('nowPlaying.autoplay')}
      </Button>
    </Show>
  );
}
