/** Browser-only harness for the real image component and media adapter. */
import { render } from 'solid-js/web';
import { CollectionGrid, CollectionRows } from '../../../src/components/CollectionView';
import { CoverImage } from '../../../src/components/CoverImage';
import { MusicListRowView } from '../../../src/components/MusicListRowView';
import { registerArtworkMetadata, registerPreviewArtwork, trackCoverUrl } from '../../../src/lib/media';

let dispose: (() => void) | undefined;
export function mount(cover: string, row = false): void {
  dispose?.();
  registerArtworkMetadata([]);
  const root = document.createElement('div');
  root.dataset.coverProbe = '';
  Object.assign(root.style, { position: 'fixed', top: '0', left: '0', width: '300px', height: '300px', zIndex: '99999' });
  document.body.append(root);
  const track = { id: 'abcdefghijk', source: 'preview' as const, cover };
  const cleanup = render(() => row
    ? <MusicListRowView title="Artwork probe" seed={track.id} cover={trackCoverUrl(track, 'thumb')} />
    : <CoverImage src={trackCoverUrl(track)} eager />, root);
  dispose = () => { cleanup(); root.remove(); };
}
export function upgrade(): void {
  registerPreviewArtwork('abcdefghijk', {
    url: 'https://i.ytimg.com/vi/abcdefghijk/maxresdefault.jpg', width: 1280, height: 720,
  });
}

export function mountCollection(layout: 'rows' | 'grid'): void {
  const root = document.createElement('div');
  root.dataset.artworkCollection = '';
  root.dataset.primaryScroll = '';
  Object.assign(root.style, { position: 'fixed', inset: '0 auto auto 0', width: '320px', height: '200px', overflow: 'auto', zIndex: '99999' });
  document.body.append(root);
  const items = Array.from({ length: 60 }, (_, index) => `/api/static/cover/probe-${index}`);
  const cover = (src: () => string) => <CoverImage src={src()} />;
  render(() => <>
    <div style={{ height: '500px' }} />
    {layout === 'rows'
      ? <CollectionRows items={items} rowHeight={56}>{cover}</CollectionRows>
      : <>
        <style>{'.artwork-probe-grid { display: grid; grid-template-columns: repeat(2, 150px); }'}</style>
        <CollectionGrid items={items} class="artwork-probe-grid" captionHeight={0}>{cover}</CollectionGrid>
      </>}
  </>, root);
}
