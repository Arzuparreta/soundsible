import { MusicListRow } from '../components/MusicListRow';
import { openContextMenu } from '../../lib/contextMenu';
import { createSignal, For } from 'solid-js';
import Button from '../components/Button';
import SongRow from '../components/SongRow';
import type { Track } from '../../types/music';
import styles from './DesignPreview.module.css';
import { registerPrimaryScroll } from '../../lib/scrollHistory';

const SAMPLE_TRACKS: Track[] = [
  { id: 't1', title: 'Midnight Drive', artist: 'Neon Forest', duration: 214 },
  { id: 't2', title: 'Paper Cranes', artist: 'Ana Mishima', duration: 187 },
  { id: 't3', title: 'Static Bloom', artist: 'The Quiet Engine', duration: 246 },
  { id: 't4', title: 'Lowlight', artist: 'Mara Vels', duration: 203 },
  { id: 't5', title: 'Cassette Sun', artist: 'Holloway', duration: 231 },
];

const PALETTE: { name: string; token: string }[] = [
  { name: 'bg-base', token: '--bg-base' },
  { name: 'bg-raised', token: '--bg-raised' },
  { name: 'bg-elevated', token: '--bg-elevated' },
  { name: 'accent', token: '--accent' },
  { name: 'accent-soft', token: '--accent-soft' },
  { name: 'brand-gold', token: '--brand-gold' },
  { name: 'success', token: '--success' },
  { name: 'danger', token: '--danger' },
];

const TYPE_SAMPLES: { label: string; size: string; weight: string }[] = [
  { label: 'Display', size: 'var(--text-display)', weight: 'var(--fw-bold)' },
  { label: 'Heading 1', size: 'var(--text-h1)', weight: 'var(--fw-bold)' },
  { label: 'Heading 2', size: 'var(--text-h2)', weight: 'var(--fw-semibold)' },
  { label: 'Title', size: 'var(--text-title)', weight: 'var(--fw-semibold)' },
  { label: 'Body — the quick brown fox', size: 'var(--text-body)', weight: 'var(--fw-regular)' },
  { label: 'Label', size: 'var(--text-label)', weight: 'var(--fw-medium)' },
  { label: 'Caption', size: 'var(--text-caption)', weight: 'var(--fw-regular)' },
];

/**
 * Design-system preview. A review surface for the locked direction
 * (dark · dense · pro · adaptive · orange) before the real views are built.
 * Doubles as the seed of the component library.
 */
export default function DesignPreview() {
  const [activeId, setActiveId] = createSignal<string | null>('t3');

  return (
    <div ref={(element) => registerPrimaryScroll(element)} class={styles.page} data-primary-scroll>
      <header class={styles.head}>
        <span class={styles.badge}>Design system · preview</span>
        <h1 class={styles.h1}>Soundsible</h1>
        <p class={styles.sub}>Dark · dense · pro — adaptive density, orange accent. SolidJS foundation.</p>
      </header>

      <section class={styles.section}>
        <h2 class={styles.h2}>Color</h2>
        <div class={styles.swatches}>
          <For each={PALETTE}>
            {(c) => (
              <div class={styles.swatch}>
                <div class={styles.chip} style={{ background: `var(${c.token})` }} />
                <span class={styles.swatchName}>{c.name}</span>
              </div>
            )}
          </For>
        </div>
      </section>

      <section class={styles.section}>
        <h2 class={styles.h2}>Type scale</h2>
        <div class={styles.typeStack}>
          <For each={TYPE_SAMPLES}>
            {(t) => (
              <div class={styles.typeRow}>
                <span class={styles.typeMeta}>{t.label}</span>
                <span style={{ 'font-size': t.size, 'font-weight': t.weight }}>
                  {t.label}
                </span>
              </div>
            )}
          </For>
        </div>
      </section>

      <section class={styles.section}>
        <h2 class={styles.h2}>Buttons</h2>
        <div class={styles.buttons}>
          <Button variant="primary">Reproducir</Button>
          <Button variant="secondary">Añadir a cola</Button>
          <Button variant="ghost">Más</Button>
          <Button variant="primary" size="sm">Pequeño</Button>
          <Button variant="secondary" disabled>Deshabilitado</Button>
        </div>
      </section>

      <section class={styles.section} data-mobile-list-preview>
        <h2 class={styles.h2}>Mobile lists</h2>
        <div class={styles.list}>
          <For each={[
            { title: 'Una canción con un título muy largo que conserva su comienzo', subtitle: 'Artista con un nombre largo', favourite: true },
            { title: 'En Favoritos, sin repetir el corazón', subtitle: 'Artista', favourite: true, favouritesKnown: true },
            { title: 'Descargando', subtitle: 'Artista', favourite: true, busy: true },
            { title: 'Artista', subtitle: '12 canciones', round: true },
            { title: 'Próxima canción', subtitle: 'Artista', annotation: 'Preparada', active: true },
          ]}>{(sample) => <MusicListRow {...sample} seed={sample.title} onActivate={() => setActiveId(sample.title)}
            onMenu={() => openContextMenu({ title: sample.title, subtitle: sample.subtitle,
              actions: [{ label: 'Reproducir', onSelect: () => setActiveId(sample.title) }] })} />}</For>
        </div>
      </section>
      <section class={styles.section}>
        <h2 class={styles.h2}>Song list</h2>
        <p class={styles.hint}>
          Click para "reproducir" (fila activa); el botón ⋯ abre el menú de acciones. Solo cambia el nodo afectado.
        </p>
        <div class={styles.list}>
          <For each={SAMPLE_TRACKS}>
            {(track, i) => (
              <SongRow track={track} index={i() + 1} active={activeId() === track.id} onPlay={(track) => setActiveId(track.id)} onMenu={() => openContextMenu({ title: track.title, actions: [{ label: 'Reproducir', onSelect: () => setActiveId(track.id) }] })} />
            )}
          </For>
        </div>
      </section>
    </div>
  );
}
