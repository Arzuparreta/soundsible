// A JSX-free module lets Vite scan this alternate recovery URL as plain JS.
export const recoverClassicAuthenticated = import.meta.glob<typeof import('./ClassicAuthenticated').default>(
  './ClassicAuthenticated.tsx',
  {
    query: '?recovery',
    import: 'default',
  },
)['./ClassicAuthenticated.tsx'];
