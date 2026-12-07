import { createSignal, onMount, Show, type Component, type ComponentProps } from 'solid-js';
import { pageVisible } from '../lib/pageVisibility';
import { playerDocked } from '../lib/playerDock';
import { nowPlayingOpen } from '../stores/core';
import type { StageBackdrop } from './StageBackdrop';

type BackdropProps = ComponentProps<typeof StageBackdrop>;
const [renderer, setRenderer] = createSignal<Component<BackdropProps>>();
let loading = false;

/** Paint the stage material immediately and share the deferred artwork renderer
 * across shell surfaces without making navigation wait for it. */
export function AmbientStageBackdrop(props: Pick<BackdropProps, 'auto'>) {
  onMount(() => {
    if (renderer() || loading) return;
    loading = true;
    void import('./StageBackdrop').then(
      module => setRenderer(() => module.StageBackdrop),
      () => { loading = false; },
    );
  });
  return (
    <Show when={renderer()} keyed>
      {(Backdrop) => (
        <Backdrop
          visible={pageVisible() && (!nowPlayingOpen() || playerDocked())}
          auto={props.auto}
          autoWide={props.auto}
        />
      )}
    </Show>
  );
}
