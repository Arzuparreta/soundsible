(() => {
  if (window.top !== window || location.origin !== __ORIGIN__) return;
  if (__CAPTURE_STARTUP_ERROR__) {
    const report = console.error.bind(console);
    console.error = (...args) => {
      report(...args);
      if (args[0] !== 'Soundsible player module failed to load') return;
      const error = args[1];
      // The smoke already captures the WebView's Document node through UIA.
      // Serialize the stack so its line breaks survive title normalization.
      document.title = 'Soundsible player module failed to load: ' + JSON.stringify({
        message: error?.message ?? String(error),
        stack: error?.stack,
      });
    };
  }
  const generation = __GENERATION__;
  const invoke = (command, args) => window.__TAURI_INTERNALS__.invoke(command, { generation, ...args });
  Object.defineProperty(window, '__SOUNDSIBLE_DESKTOP__', {
    value: Object.freeze({
      handshake: () => invoke('desktop_handshake', {}),
      appearance: (theme, colors, variants) => invoke('desktop_appearance', { theme, colors, variants }),
      // Native media state and actions served only the Linux app's MPRIS
      // service. Players of older stations still publish and register (one
      // publishes on dispose without asking first), so both stay as no-ops.
      publish: () => Promise.resolve(),
      onAction: () => () => {},
    }),
  });
})();
