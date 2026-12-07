let registered = false;

export function registerClassicServiceWorker(): void {
  if (registered || import.meta.env.DEV) return;
  if (typeof navigator === 'undefined' || !('serviceWorker' in navigator)) return;
  registered = true;
  void navigator.serviceWorker
    .register('/classic/sw.js', { scope: '/classic/' })
    .catch(() => {});
}
