#!/usr/bin/env node
import { readFile, writeFile } from 'node:fs/promises';

// Keys used by native controls or emitted by the station's content pages.
const catalogues = {
  shell: {
    directory: '../ui_web/src/lib/i18n/shell/',
    keys: [
      'common.cancel',
      'common.close',
      'common.loadFailed',
      'common.loading',
      'common.more',
      'common.play',
      'common.retry',
      'common.save',
      'common.undo',
      'toast.playlistDuplicateSuffix',
      'toast.playlistDuplicateSuffixN',
      'musicList.moveDown',
      'musicList.moveUp',
      'nav.home',
      'nav.library',
      'nav.search',
      'nowPlaying.autoplay',
      'nowPlaying.autoplayAfter',
      'nowPlaying.autoplayStops',
      'nowPlaying.autoplayTurnOff',
      'nowPlaying.autoplayTurnOn',
      'nowPlaying.clearManualQueue',
      'nowPlaying.clearRequestsAction',
      'nowPlaying.contextNoUpcoming',
      'nowPlaying.contextRemove',
      'nowPlaying.contextUntitled',
      'nowPlaying.findingSimilar',
      'nowPlaying.manualQueue',
      'nowPlaying.queue',
      'nowPlaying.queueEmpty',
      'nowPlaying.radioBasedOn',
      'nowPlaying.radioQueue',
      'nowPlaying.removeFromQueue',
      'nowPlaying.shuffle',
      'nowPlaying.stopRadio',
      'nowPlaying.stopRadioAction',
      'nowPlaying.turnOff',
      'nowPlaying.turnOn',
      'omnibar.findingMore',
      'pairDevice.empty',
      'pairDevice.lastUsed',
      'pairDevice.never',
      'pairDevice.pairedFallback',
      'pairDevice.phoneType',
      'pairDevice.revoke',
      'pairDevice.revokeConfirm',
      'pairDevice.revokeFailed',
      'pairDevice.revokeMsg',
      'pairDevice.revokeTitle',
      'settings.group.thisDevice',
      'settings.pairedDevices',
      'podcasts.country',
      'podcasts.countryHint',
      'podcasts.skipBack',
      'podcasts.skipForward',
      'search.recentsSection',
      'searchHome.albums',
      'searchHome.artists',
      'searchHome.exploreFrom',
      'searchHome.moreLike',
      'searchHome.newReleases',
      'searchHome.popularAlbums',
      'searchHome.popularArtists',
      'searchHome.reasonExploreFrom',
      'searchHome.reasonMoreLike',
      'searchHome.recordTypeEp',
      'searchHome.recordTypeSingle',
      'searchHome.releaseRadar',
      'searchHome.seeAll',
      'searchHome.similarTo',
      'searchHome.songs',
      'settings.accentSource',
      'settings.appearance',
      'settings.autoplay',
      'settings.autoUpdateCurlCffi',
      'settings.autoUpdateYtdlp',
      'settings.downloads',
      'settings.group.recommendations',
      'settings.group.updates',
      'settings.learnActivity',
      'settings.learnActivityNote',
      'settings.note.autoplay',
      'settings.note.quality',
      'settings.note.updates',
      'settings.quality',
      'settings.qualityHigh',
      'settings.qualityLow',
      'settings.qualityNormal',
      'settings.resetLearning',
      'settings.resetLearningConfirm',
      'settings.searchHistory',
      'settings.theme',
      'settings.themeDark',
      'settings.themeLight',
      'settings.themeSystem',
      'settings.toast.notSaved',
    ],
  },
  main: {
    directory: '../ui_web/src/main/i18n/',
    keys: [
      'album.moreBy',
      'search.chooseVersion',
      'settings.resetLearningDone',
      'artist.albums',
      'artist.latestRelease',
      'artist.related',
      'artist.singlesEps',
      'artist.topTracks',
      'collection.save',
      'collection.unsave',
      'library.albumFilterAll',
      'library.albumFilterByGenre',
      'library.albumFilterByYear',
      'library.albumFilterTitle',
      'library.albumSort.alphabeticalByArtist',
      'library.albumSort.alphabeticalByName',
      'library.albumSort.byYear',
      'library.albumSort.frequent',
      'library.albumSort.newest',
      'library.albumSortTitle',
      'library.albums',
      'library.artists',
      'library.emptyAlbumFilter',
      'library.filterCollection',
      'library.filterDownloaded',
      'library.filterLoadedEpisodes',
      'library.filterTitle',
      'library.noCollectionMatches',
      'library.playlists',
      'library.songs',
      'library.sortAZ',
      'library.sortFavFirst',
      'library.sortRecent',
      'library.sortTitle',
      'lyricsPanel.adjust',
      'lyricsPanel.adjustHint',
      'lyricsPanel.alignHint',
      'lyricsPanel.cancelAdjust',
      'lyricsPanel.resetTiming',
      'lyricsPanel.timingSaveFailed',
      'lyricsPanel.error',
      'lyricsPanel.instrumental',
      'lyricsPanel.loading',
      'lyricsPanel.noTrack',
      'lyricsPanel.notFound',
      'lyricsPanel.retry',
      'lyricsPanel.source',
      'lyricsPanel.unavailable',
      'musicExplorer.edit',
      'coverPicker.empty',
      'coverPicker.header',
      'coverPicker.none',
      'nav.podcasts',
      'nowPlaying.lyricsLabel',
      'playlistActions.deleteConfirm',
      'playlistActions.changeCover',
      'playlistActions.deleteList',
      'playlistActions.duplicate',
      'playlistActions.deleteMsg',
      'playlistActions.renameConfirm',
      'playlistActions.renameTitle',
      'playlistDetail.ariaOptions',
      'playlistDetail.empty',
      'playlistPicker.empty',
      'playlists.empty',
      'playlists.new',
      'playlists.newConfirm',
      'playlists.newPlaceholder',
      'podcastShow.downloadedOnStation',
      'podcastShow.empty',
      'podcastShow.episodeFilters',
      'podcastShow.loadMore',
      'podcastShow.noDownloaded',
      'podcastShow.showAll',
      'podcastShow.unsubscribe',
      'podcasts.allCategories',
      'podcasts.category',
      'podcasts.chartFailed',
      'podcasts.episodesFailed',
      'podcasts.hint',
      'podcasts.noCategoryResults',
      'podcasts.noResults',
      'podcasts.searchPlaceholder',
      'podcasts.subscribe',
      'podcasts.topCountry',
      'podcasts.topEpisodes',
      'podcasts.yourShows',
      'savedEntities.empty',
      'savedEntities.remove',
      'savedEntities.save',
      'savedEntities.title',
      'search.backToMusic',
      'search.removeRecent',
      'search.searchInYt',
      'search.seeAllSongs',
      'search.tabAll',
      'search.tabAlbums',
      'search.tabArtists',
      'search.tabSongs',
      'search.topResultSection',
      'search.ytDirectSection',
      'search.ytNoResults',
      'search.ytResultsSection',
      'searchHome.badgeNew',
      'searchHome.coldHint',
      'searchHome.empty',
      'searchHome.error',
      'searchHome.preparing',
      'searchHome.refresh',
      'searchHome.sectionEmpty',
      'metadataEditor.title',
      'metadataEditor.uploadCover',
      'metadataEditor.removeCover',
      'metadataEditor.fieldTitle',
      'metadataEditor.fieldArtist',
      'metadataEditor.fieldAlbum',
      'metadataEditor.fieldAlbumArtist',
      'metadataEditor.cancel',
      'metadataEditor.save',
      'trackActions.editData',
      'trackActions.addFav',
      'trackActions.addToPlaylist',
      'trackActions.addToQueue',
      'trackActions.deleteConfirm',
      'trackActions.feedbackFailed',
      'trackActions.feedbackSaved',
      'trackActions.lessFromArtist',
      'trackActions.notInterested',
      'trackActions.playNext',
      'trackActions.removeFav',
      'trackActions.share',
    ],
  },
};

const locales = { en: 'en', es: 'es', fr: 'fr', zh: 'zh-Hans' };
const nativeStrings = {
  'native.search.submitYouTube': {
    en: 'Tap Search to look on YouTube.', es: 'Toca Buscar para buscar en YouTube.',
    fr: 'Touchez Rechercher pour lancer la recherche sur YouTube.', zh: '轻点“搜索”在 YouTube 上搜索。',
  },
  'native.search.clearHistory': {
    en: 'Clear recent searches', es: 'Borrar búsquedas recientes',
    fr: 'Effacer les recherches récentes', zh: '清除最近的搜索',
  },
  'native.lyrics.followPlayback': {
    en: 'Follow playback', es: 'Seguir la reproducción',
    fr: 'Suivre la lecture', zh: '跟随播放',
  },
  'native.lyrics.ineligible': {
    en: 'Lyrics are unavailable for this playback.',
    es: 'La letra no está disponible para esta reproducción.',
    fr: 'Les paroles ne sont pas disponibles pour cette lecture.',
    zh: '当前播放内容没有可用歌词。',
  },
  'native.lyrics.timingUnavailable': {
    en: 'These lyrics may be timed for another version of this song.',
    es: 'Puede que esta letra esté sincronizada con otra versión de la canción.',
    fr: 'Ces paroles peuvent être synchronisées avec une autre version du morceau.',
    zh: '此歌词的时间可能对应歌曲的其他版本。',
  },
};
const strings = {};
const placeholder = /\{([a-zA-Z][a-zA-Z0-9_]*)\}/g;
const names = (value) => [...new Set([...value.matchAll(placeholder)].map((match) => match[1]))].sort();

for (const [catalogue, { directory, keys }] of Object.entries(catalogues)) {
  const dictionaries = await Promise.all(Object.keys(locales).map(async (code) => {
    const module = await import(new URL(`${directory}${code}.ts`, import.meta.url));
    return [code, module[code]];
  }));
  for (const key of keys) {
    let parameters;
    const localizations = {};
    for (const [code, dictionary] of dictionaries) {
      const value = key.split('.').reduce((entry, component) => entry?.[component], dictionary);
      if (typeof value !== 'string') throw new Error(`${code}: missing ${catalogue}.${key}`);
      parameters ??= names(value);
      if (names(value).join(',') !== parameters.join(',')) {
        throw new Error(`${code}: different placeholders for ${catalogue}.${key}`);
      }
      localizations[locales[code]] = {
        stringUnit: {
          state: 'translated',
          value: value.replace(placeholder, (_, name) => `%${parameters.indexOf(name) + 1}$@`),
        },
      };
    }
    strings[`${catalogue}.${key}`] = { extractionState: 'manual', localizations };
  }
}

for (const [key, translations] of Object.entries(nativeStrings)) {
  const localizations = Object.fromEntries(Object.entries(locales).map(([code, locale]) => [
    locale, { stringUnit: { state: 'translated', value: translations[code] } },
  ]));
  strings[key] = { extractionState: 'manual', localizations };
}

const path = new URL('../ios/App/Resources/Station.xcstrings', import.meta.url);
const expected = JSON.stringify({ sourceLanguage: 'en', strings, version: '1.0' }, null, 2) + '\n';
if (process.argv[2] === '--write') {
  await writeFile(path, expected);
} else if (process.argv[2] === '--check') {
  if (await readFile(path, 'utf8') !== expected) {
    console.error('Station.xcstrings is stale. Run node scripts/ios_strings.mjs --write.');
    process.exitCode = 1;
  }
} else {
  console.error('Usage: node scripts/ios_strings.mjs --check|--write');
  process.exitCode = 2;
}
