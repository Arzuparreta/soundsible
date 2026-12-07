import { For } from 'solid-js';
import { backdropSlots, createStageBackdrops } from '../lib/stageBackdrop';
import { ArtworkBackdrop } from './ArtworkBackdrop';
import styles from './StageBackdrop.module.css';

/** One cover as a full-bleed backdrop, with the stage's treatment (the TV home and Now Playing). */
export function CoverBackdrop(props: { artwork: Parameters<typeof ArtworkBackdrop>[0]['artwork'] }) {
  return <ArtworkBackdrop artwork={props.artwork} active visible class={styles.backdrop} activeClass={styles.backdropActive} />;
}

export function StageBackdrop(props: {
  visible: boolean;
  drift?: boolean;
  hideLayers?: boolean;
  auto?: boolean;
  autoWide?: boolean;
  playerMarks?: boolean;
}) {
  const backdrops = createStageBackdrops();

  return (
    <div class={styles.layers} aria-hidden="true">
      <For each={backdropSlots}>{slot => (
        <ArtworkBackdrop
          class={styles.backdrop}
          activeClass={styles.backdropActive}
          driftClass={props.drift ? styles.backdropDrift : undefined}
          hiddenClass={styles.backdropHidden}
          hidden={props.hideLayers}
          playerMark={props.playerMarks}
          artwork={backdrops()[slot]}
          active={backdrops().active === slot}
          visible={props.visible}
        />
      )}</For>
      <div
        class={styles.wash}
        classList={{
          [styles.washAuto]: Boolean(props.auto),
          [styles.washAutoWide]: Boolean(props.autoWide),
        }}
        data-player-veil={props.playerMarks ? '' : undefined}
        aria-hidden="true"
      />
      <div class={styles.grain} aria-hidden="true" />
    </div>
  );
}
