// A JSX-free module lets Vite scan this alternate recovery URL as plain JS.
export const recoverAutoMode = import.meta.glob<typeof import('./AutoMode').AutoMode>('./AutoMode.tsx', {
  query: '?recovery',
  import: 'AutoMode',
})['./AutoMode.tsx'];

export const recoverLyricsPanel = import.meta.glob<typeof import('./LyricsPanel').LyricsPanel>('./LyricsPanel.tsx', {
  query: '?recovery',
  import: 'LyricsPanel',
})['./LyricsPanel.tsx'];
