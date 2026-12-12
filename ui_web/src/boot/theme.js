/* Applied before first paint. The palette generator is shared with the app. */
(function () {
  __CUSTOM_COLORS__
  var themes = __THEMES__;
  var colors = __THEME_COLORS__;
  var stored;
  try { stored = localStorage.getItem('theme'); } catch (e) {}
  var preference = themes.indexOf(stored) === -1 ? DEFAULT_COLOR_MODE : stored;
  var savedColors = preference === 'custom' ? readSavedCustomColors() : null;
  var mode = selectedColorMode(preference, customColorMode(readCustomScheme(), !!savedColors));
  var scheme = resolveColorMode(mode);
  var palette = preference === 'custom' ? deriveCustomColors(savedColors || DEFAULT_CUSTOM_COLORS, scheme) : null;
  var resolved = palette ? palette.scheme : scheme;
  stampCustomColors(palette);
  document.documentElement.dataset.theme = resolved;
  var meta = document.querySelector('meta[name="theme-color"]');
  if (meta) meta.setAttribute('content', palette ? palette.tokens['bg-base'] : colors[resolved]);
})();
