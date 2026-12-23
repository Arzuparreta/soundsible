import { createEffect, createMemo, onCleanup, Show, type JSX } from 'solid-js';
import { readPlaybackSession } from '../lib/playbackSession';
import type { RemotePlaybackState } from '../lib/api';
import { t } from '../lib/i18n';
import { Control } from '../design/Control';
import { CloseIcon } from '../design/icons';
import styles from './ResumeBanner.module.css';

/** DJ sessions come back as DJ sessions, so the offer says which one it is
 * — picking up a route, its sources and its direction is a different act from
 * picking up a song. */
const isAutoSession = (remote: RemotePlaybackState) =>
  readPlaybackSession(remote.session)?.mode === 'auto';

const SWIPE_START_PX = 10;
const SWIPE_DISMISS_Y = -44;
const SWIPE_DISMISS_X = 72;
const FLICK_MAX_MS = 240;
const FLICK_DISMISS_Y = -24;
const FLICK_DISMISS_X = 40;

/** The offer to pick up playback from another device; each client decides what accepting does. */
export function ResumeBannerView(props: { offer: RemotePlaybackState | null; busy?: boolean; onResume: () => void; onDismiss: () => void }) {
  createEffect(() => {
    if (!props.offer) return;
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === 'Escape' && !props.busy) {
        event.preventDefault();
        props.onDismiss();
      }
    };
    window.addEventListener('keydown', onKeyDown);
    onCleanup(() => window.removeEventListener('keydown', onKeyDown));
  });

  return (
    <Show when={props.offer}>
      {(s) => {
        // Read once per offer: unpacking a session is a walk over a whole queue.
        const auto = createMemo(() => isAutoSession(s()));
        let bannerEl: HTMLDivElement | undefined;
        let drag: { id: number; x: number; y: number; startedAt: number; axis: 'x' | 'y' | null; dx: number; dy: number } | null = null;
        let suppressClick = false;

        const paintOffset = (dx: number, dy: number, active: boolean) => {
          if (!bannerEl) return;
          if (!active) {
            delete bannerEl.dataset.swiping;
            bannerEl.style.removeProperty('--resume-swipe-x');
            bannerEl.style.removeProperty('--resume-swipe-y');
            bannerEl.style.removeProperty('--resume-swipe-opacity');
            return;
          }
          bannerEl.dataset.swiping = '';
          bannerEl.style.setProperty('--resume-swipe-x', `${dx}px`);
          bannerEl.style.setProperty('--resume-swipe-y', `${dy}px`);
          const progress = Math.min(1, Math.max(Math.abs(dx) / 140, Math.max(0, -dy) / 90));
          bannerEl.style.setProperty('--resume-swipe-opacity', String(Math.max(0.25, 1 - progress * 0.7)));
        };

        const resetDrag = () => {
          drag = null;
          paintOffset(0, 0, false);
        };

        const onPointerDown: JSX.EventHandler<HTMLDivElement, PointerEvent> = (event) => {
          suppressClick = false;
          if (props.busy || drag || !event.isPrimary) { resetDrag(); return; }
          if (event.pointerType === 'mouse' && event.button !== 0) return;
          drag = { id: event.pointerId, x: event.clientX, y: event.clientY, startedAt: Date.now(), axis: null, dx: 0, dy: 0 };
        };

        const onPointerMove: JSX.EventHandler<HTMLDivElement, PointerEvent> = (event) => {
          if (!drag || event.pointerId !== drag.id) return;
          const dx = event.clientX - drag.x;
          const dy = event.clientY - drag.y;
          if (!drag.axis) {
            if (Math.max(Math.abs(dx), Math.abs(dy)) < SWIPE_START_PX) return;
            if (Math.abs(dy) >= Math.abs(dx) && dy < 0) drag.axis = 'y';
            else if (Math.abs(dx) > Math.abs(dy)) drag.axis = 'x';
            else { resetDrag(); return; }
            suppressClick = true;
            event.currentTarget.setPointerCapture?.(event.pointerId);
          }
          drag.dx = drag.axis === 'x' ? dx : 0;
          drag.dy = drag.axis === 'y' ? Math.min(0, dy) : 0;
          paintOffset(drag.dx, drag.dy, true);
        };

        const onPointerUp: JSX.EventHandler<HTMLDivElement, PointerEvent> = (event) => {
          if (!drag || event.pointerId !== drag.id) return;
          const fastFlick = Date.now() - drag.startedAt <= FLICK_MAX_MS;
          const dismiss = !props.busy && (
            (drag.axis === 'y' && (drag.dy <= SWIPE_DISMISS_Y || (fastFlick && drag.dy <= FLICK_DISMISS_Y))) ||
            (drag.axis === 'x' && (Math.abs(drag.dx) >= SWIPE_DISMISS_X || (fastFlick && Math.abs(drag.dx) >= FLICK_DISMISS_X)))
          );
          resetDrag();
          if (dismiss) props.onDismiss();
        };

        return (
        <div
          ref={(element) => {
            bannerEl = element;
            const consumeSwipeClick = (event: MouseEvent) => {
              if (suppressClick) { event.preventDefault(); event.stopPropagation(); suppressClick = false; }
            };
            element.addEventListener('click', consumeSwipeClick, true);
            onCleanup(() => element.removeEventListener('click', consumeSwipeClick, true));
          }}
          class={styles.banner}
          role="dialog"
          aria-label={t('resumeBanner.aria')}
          data-resume-banner
          onPointerDown={onPointerDown}
          onPointerMove={onPointerMove}
          onPointerUp={onPointerUp}
          onPointerCancel={resetDrag}
          onLostPointerCapture={(event) => { if (event.target === event.currentTarget) resetDrag(); }}
        >
          <div class={styles.icon} aria-hidden="true">
            <svg viewBox="0 0 24 24" width="22" height="22" fill="none" stroke="currentColor" stroke-width="2">
              <path d="M5 3v18l15-9z" />
            </svg>
          </div>
          <div class={styles.text}>
            <span class={styles.title}>
              {auto() ? t('resumeBanner.autoTitle') : t('resumeBanner.bannerTitle')}
            </span>
            <span class={styles.sub}>
              {s().track?.title ?? t('resumeBanner.fallbackTrack')}
              {auto() ? ` · ${t('resumeBanner.autoSession')}` : ''}
              {' · '}
              {t('resumeBanner.fromDevice', { device: s().device_name ?? t('resumeBanner.fallbackDevice') })}
            </span>
          </div>
          <Control
            class={styles.close}
            aria-label={t('common.close')}
            disabled={props.busy}
            onClick={() => props.onDismiss()}
          >
            <CloseIcon size={16} />
          </Control>
          <div class={styles.actions}>
            <button class={styles.no} type="button" disabled={props.busy} onClick={() => props.onDismiss()}>
              {t('resumeBanner.no')}
            </button>
            <button class={styles.yes} type="button" disabled={props.busy} onClick={() => props.onResume()}>
              {t('resumeBanner.resume')}
            </button>
          </div>
        </div>
        );
      }}
    </Show>
  );
}
