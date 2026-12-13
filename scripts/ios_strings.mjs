#!/usr/bin/env node
import { readFile, writeFile } from 'node:fs/promises';

// Keys used by native controls or emitted by the station's content pages.
const catalogues = {
  shell: {
    directory: '../ui_web/src/lib/i18n/shell/',
    namespaces: [
      'brand', 'nav', 'common', 'omnibar', 'nowPlaying', 'autoMode', 'modeChange', 'autoplay',
      'library', 'collection', 'search', 'searchHome', 'musicExplorer', 'musicList',
      'settings', 'accessibility', 'podcasts', 'deviceSheet', 'pairDevice', 'resumeBanner',
      'songRow', 'confirm', 'prompt', 'libraryView', 'format', 'toast', 'password',
      'login', 'account', 'invite', 'users', 'scrobbling', 'social', 'updates',
      'components', 'savedEntities',
    ],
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
      'deviceSheet.emptyOthers',
      'deviceSheet.failed',
      'deviceSheet.fallbackDevice',
      'deviceSheet.locked',
      'deviceSheet.needsGesture',
      'deviceSheet.notFound',
      'deviceSheet.nothingPlaying',
      'deviceSheet.offline',
      'deviceSheet.playingOnDevice',
      'deviceSheet.sendingTo',
      'deviceSheet.timeout',
      'deviceSheet.title',
      'deviceSheet.unsupported',
      'deviceSheet.updateRequired',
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
    namespaces: [
      'favourites', 'downloads', 'playlists', 'playlistDetail', 'migrate', 'artist', 'album',
      'placeholder', 'trackActions', 'artistActions', 'albumActions', 'playlistActions',
      'coverPicker', 'metadataEditor', 'playlistPicker', 'lyricsPanel', 'searchPanel',
      'searchResultRow', 'trackList', 'subsonic', 'djErrand', 'tvApprove', 'savedEntities',
      'searchHome', 'musicExplorer', 'nav', 'common', 'nowPlaying', 'autoMode', 'library',
      'collectionControl', 'collection', 'search', 'settings', 'podcasts', 'podcastShow',
      'songRow',
    ],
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
      'trackActions.playOnDevice',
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
  'native.lyrics.enriching': {
    en: 'Syncing word timing…',
    es: 'Sincronizando tiempos por palabra…',
    fr: 'Synchronisation mot à mot…',
    zh: '正在同步逐字时间…',
  },
  'native.lyrics.refresh': {
    en: 'Refresh lyrics',
    es: 'Actualizar letra',
    fr: 'Actualiser les paroles',
    zh: '刷新歌词',
  },
  'native.camera.denied': {
    en: 'Camera access was denied. Enable camera permission in iOS Settings to scan pairing codes.',
    es: 'Se denegó el acceso a la cámara. Activa el permiso de cámara en Ajustes de iOS para escanear códigos.',
    fr: 'L’accès à la caméra a été refusé. Activez l’autorisation dans Réglages iOS pour scanner les codes.',
    zh: '相机权限已被拒绝。请在 iOS 设置中允许使用相机以扫描配对码。',
  },
  'native.camera.openSettings': {
    en: 'Open iOS Settings',
    es: 'Abrir Ajustes de iOS',
    fr: 'Ouvrir les réglages iOS',
    zh: '打开 iOS 设置',
  },
  'native.camera.unavailable': {
    en: 'No camera is available on this device.',
    es: 'No hay ninguna cámara disponible en este dispositivo.',
    fr: 'Aucune caméra n’est disponible sur cet appareil.',
    zh: '此设备没有可用相机。',
  },
  'native.playback.sleepTimer': {
    en: 'Sleep timer',
    es: 'Temporizador',
    fr: 'Minuterie de veille',
    zh: '睡眠定时',
  },
  'native.playback.sleepOff': {
    en: 'Off',
    es: 'Desactivado',
    fr: 'Désactivé',
    zh: '关闭',
  },
  'native.playback.sleepMinutes': {
    en: '{minutes} minutes',
    es: '{minutes} minutos',
    fr: '{minutes} minutes',
    zh: '{minutes} 分钟',
  },
  'native.playback.sleepEndOfTrack': {
    en: 'End of current track',
    es: 'Al finalizar la pista actual',
    fr: 'Fin du morceau en cours',
    zh: '当前曲目结束后',
  },
  'native.playback.speed': {
    en: 'Playback speed',
    es: 'Velocidad de reproducción',
    fr: 'Vitesse de lecture',
    zh: '播放速度',
  },
  'native.playback.airplay': {
    en: 'Audio output',
    es: 'Salida de audio',
    fr: 'Sortie audio',
    zh: '音频输出',
  },
  'native.playback.loudnessActive': {
    en: 'Volume leveled ({db} dB)',
    es: 'Volumen nivelado ({db} dB)',
    fr: 'Volume nivelé ({db} dB)',
    zh: '已平衡音量 ({db} dB)',
  },
  'native.theme.studio': {
    en: 'Custom theme studio',
    es: 'Estudio de tema personalizado',
    fr: 'Atelier de thème personnalisé',
    zh: '自定义主题工作室',
  },
  'native.theme.canvasColor': {
    en: 'Canvas color',
    es: 'Color de fondo',
    fr: 'Couleur d’arrière-plan',
    zh: '画布颜色',
  },
  'native.theme.accentColor': {
    en: 'Accent color',
    es: 'Color de acento',
    fr: 'Couleur d’accentuation',
    zh: '强调色',
  },
  'native.theme.schemeAuto': {
    en: 'Auto',
    es: 'Automático',
    fr: 'Automatique',
    zh: '自动',
  },
  'native.theme.schemeDark': {
    en: 'Dark canvas',
    es: 'Fondo oscuro',
    fr: 'Fond sombre',
    zh: '深色画布',
  },
  'native.theme.schemeLight': {
    en: 'Light canvas',
    es: 'Fondo claro',
    fr: 'Fond clair',
    zh: '浅色画布',
  },
  'native.theme.reset': {
    en: 'Reset theme colors',
    es: 'Restablecer colores del tema',
    fr: 'Réinitialiser les couleurs du thème',
    zh: '重置主题颜色',
  },
  'native.tabs.customize': {
    en: 'Tab bar layout',
    es: 'Pestañas de navegación',
    fr: 'Barre d’onglets',
    zh: '标签栏布局',
  },
  'native.tabs.reset': {
    en: 'Reset default tabs',
    es: 'Restablecer pestañas',
    fr: 'Réinitialiser les onglets',
    zh: '重置默认标签页',
  },
  'native.haptics.title': {
    en: 'Tactile feedback',
    es: 'Respuesta háptica',
    fr: 'Retour haptique',
    zh: '触感反馈',
  },
  'native.haptics.subtitle': {
    en: 'Play subtle haptics on playback controls and confirmations.',
    es: 'Vibra sutilmente en controles de reproducción y confirmaciones.',
    fr: 'Produit une légère vibration sur les contrôles et confirmations.',
    zh: '在播放控制和确认操作时提供轻微触感反馈。',
  },
  'native.offline.clearCache': {
    en: 'Clear image cache',
    es: 'Vaciar caché de imágenes',
    fr: 'Vider le cache d’images',
    zh: '清除图片缓存',
  },
  'native.offline.storageUsed': {
    en: 'Storage used',
    es: 'Almacenamiento usado',
    fr: 'Stockage utilisé',
    zh: '已用存储空间',
  },
  'native.offline.limit': {
    en: 'Offline cache limit',
    es: 'Límite sin conexión',
    fr: 'Limite hors ligne',
    zh: '离线缓存上限',
  },
  'native.settings.searchPlaceholder': {
    en: 'Search settings',
    es: 'Buscar en ajustes',
    fr: 'Rechercher dans les réglages',
    zh: '搜索设置',
  },
  'native.settings.groupAccount': {
    en: 'Account & Station',
    es: 'Cuenta y estación',
    fr: 'Compte et station',
    zh: '账户与站点',
  },
  'native.settings.groupPlayback': {
    en: 'Listening & Interface',
    es: 'Reproducción e interfaz',
    fr: 'Écoute et interface',
    zh: '播放与界面',
  },
  'native.settings.groupSystem': {
    en: 'Library & System',
    es: 'Biblioteca y sistema',
    fr: 'Bibliothèque et système',
    zh: '资料库与系统',
  },
  'native.settings.appVersion': {
    en: 'iOS app version',
    es: 'Versión de la app iOS',
    fr: 'Version de l’app iOS',
    zh: 'iOS 应用版本',
  },
  'native.settings.stationVersion': {
    en: 'Station version',
    es: 'Versión de la estación',
    fr: 'Version de la station',
    zh: '站点版本',
  },
  'native.actions.goToArtist': {
    en: 'Go to artist',
    es: 'Ir al artista',
    fr: 'Voir l’artiste',
    zh: '前往艺人',
  },
  'native.actions.openAlbum': {
    en: 'Open album',
    es: 'Abrir álbum',
    fr: 'Ouvrir l’album',
    zh: '打开专辑',
  },
  'native.actions.removeStationDownload': {
    en: 'Remove station audio',
    es: 'Eliminar audio de la estación',
    fr: 'Supprimer l’audio de la station',
    zh: '移除站点音频',
  },
  'native.actions.deleteFromLibrary': {
    en: 'Remove from library',
    es: 'Eliminar de la biblioteca',
    fr: 'Supprimer de la bibliothèque',
    zh: '从资料库移除',
  },
  'native.migration.chooseFile': {
    en: 'Choose export file…',
    es: 'Elegir archivo de exportación…',
    fr: 'Choisir un fichier d’exportation…',
    zh: '选择导出文件…',
  },
  'native.siri.playMusicTitle': {
    en: 'Play music on Soundsible',
    es: 'Reproducir música en Soundsible',
    fr: 'Lire de la musique sur Soundsible',
    zh: '在 Soundsible 上播放音乐',
  },
  'native.siri.pauseTitle': {
    en: 'Pause Soundsible',
    es: 'Pausar Soundsible',
    fr: 'Mettre en pause Soundsible',
    zh: '暂停 Soundsible',
  },
  'native.siri.resumeTitle': {
    en: 'Resume Soundsible',
    es: 'Reanudar Soundsible',
    fr: 'Reprendre Soundsible',
    zh: '继续播放 Soundsible',
  },
  'native.siri.skipTitle': {
    en: 'Next track on Soundsible',
    es: 'Siguiente pista en Soundsible',
    fr: 'Piste suivante sur Soundsible',
    zh: '在 Soundsible 上播放下一曲',
  },
  'native.siri.djTitle': {
    en: 'Start DJ mode on Soundsible',
    es: 'Iniciar modo DJ en Soundsible',
    fr: 'Démarrer le mode DJ sur Soundsible',
    zh: '在 Soundsible 上开启 DJ 模式',
  },
  'native.siri.playlistTitle': {
    en: 'Play playlist on Soundsible',
    es: 'Reproducir lista en Soundsible',
    fr: 'Lire la playlist sur Soundsible',
    zh: '在 Soundsible 上播放歌单',
  },
  'native.siri.noActiveQueue': {
    en: 'Open Soundsible and connect to your station to start playback.',
    es: 'Abre Soundsible y conéctate a tu estación para iniciar la reproducción.',
    fr: 'Ouvrez Soundsible et connectez-vous à votre station pour lancer la lecture.',
    zh: '请打开 Soundsible 并连接到你的站点以开始播放。',
  },
  'native.nav.discover': {
    en: 'Discover',
    es: 'Descubrir',
    fr: 'Découvrir',
    zh: '发现',
  },
  'native.nav.dj': {
    en: 'DJ',
    es: 'DJ',
    fr: 'DJ',
    zh: 'DJ',
  },
  'native.nav.downloads': {
    en: 'Downloads',
    es: 'Descargas',
    fr: 'Téléchargements',
    zh: '下载',
  },
  'native.common.done': {
    en: 'Done',
    es: 'Listo',
    fr: 'Terminé',
    zh: '完成',
  },
  'native.common.ok': {
    en: 'OK',
    es: 'Aceptar',
    fr: 'OK',
    zh: '确定',
  },
  'native.dj.bridge': {
    en: 'Bridge',
    es: 'Puente',
    fr: 'Transition',
    zh: '过渡',
  },
  'native.dj.mixing': {
    en: 'DJ Mixing',
    es: 'Mezcla DJ',
    fr: 'Mixage DJ',
    zh: 'DJ 混音',
  },
  'native.dj.promote': {
    en: 'Play next in route',
    es: 'Subir en la ruta',
    fr: 'Monter dans le programme',
    zh: '在路线中提前',
  },
  'native.dj.repair': {
    en: 'Repair route',
    es: 'Reparar ruta',
    fr: 'Réparer le programme',
    zh: '修复路线',
  },
  'native.dj.stop': {
    en: 'End DJ session',
    es: 'Finalizar sesión DJ',
    fr: 'Terminer la session DJ',
    zh: '结束 DJ 会话',
  },
  'native.dj.addSource': {
    en: 'Add source',
    es: 'Añadir fuente',
    fr: 'Ajouter une source',
    zh: '添加来源',
  },
  'native.dj.noSources': {
    en: 'Choose a playlist, album, or song to start a DJ session.',
    es: 'Elige una lista, álbum o canción para iniciar una sesión DJ.',
    fr: 'Choisissez une playlist, un album ou un titre pour démarrer une session DJ.',
    zh: '选择一个歌单、专辑或歌曲开始 DJ 会话。',
  },
  'native.queue.reorder': {
    en: 'Reorder queue',
    es: 'Reordenar cola',
    fr: 'Réorganiser la file',
    zh: '调整队列顺序',
  },
  'native.connect.transferTo': {
    en: 'Transfer here',
    es: 'Transferir aquí',
    fr: 'Transférer ici',
    zh: '传输到此设备',
  },
  'native.connect.controllingRemote': {
    en: 'Controlling {device}',
    es: 'Controlando {device}',
    fr: 'Contrôle de {device}',
    zh: '正在控制 {device}',
  },
  'native.playback.sleepRemaining': {
    en: 'Sleep timer ({time})',
    es: 'Temporizador ({time})',
    fr: 'Minuterie ({time})',
    zh: '睡眠定时 ({time})',
  },
  'native.auth.pairCode': {
    en: 'Code',
    es: 'Código',
    fr: 'Code',
    zh: '配对码',
  },
  'native.auth.signIn': {
    en: 'Sign in',
    es: 'Iniciar sesión',
    fr: 'Se connecter',
    zh: '登录',
  },
  'native.auth.invite': {
    en: 'Invite',
    es: 'Invitación',
    fr: 'Invitation',
    zh: '邀请',
  },
  'native.auth.manualToken': {
    en: 'Token',
    es: 'Token',
    fr: 'Jeton',
    zh: '令牌',
  },
  'native.auth.scanQR': {
    en: 'Scan QR',
    es: 'Escanear QR',
    fr: 'Scanner le QR',
    zh: '扫描二维码',
  },
};
const strings = {};
const placeholder = /\{([a-zA-Z][a-zA-Z0-9_]*)\}/g;
const names = (value) => [...new Set([...value.matchAll(placeholder)].map((match) => match[1]))].sort();

function collectNamespaceKeys(dictionary, namespaces = []) {
  const found = [];
  function walk(node, prefix) {
    for (const [segment, value] of Object.entries(node || {})) {
      const next = `${prefix}.${segment}`;
      if (typeof value === 'string') {
        found.push(next);
      } else if (value && typeof value === 'object' && !Array.isArray(value)) {
        walk(value, next);
      }
    }
  }
  for (const namespace of namespaces) {
    if (dictionary?.[namespace] && typeof dictionary[namespace] === 'object') {
      walk(dictionary[namespace], namespace);
    }
  }
  return found;
}

for (const [catalogue, { directory, keys, namespaces }] of Object.entries(catalogues)) {
  const dictionaries = await Promise.all(Object.keys(locales).map(async (code) => {
    const module = await import(new URL(`${directory}${code}.ts`, import.meta.url));
    return [code, module[code]];
  }));
  const english = dictionaries.find(([code]) => code === 'en')[1];
  const allKeys = [...new Set([...keys, ...collectNamespaceKeys(english, namespaces)])].sort();
  for (const key of allKeys) {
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
  const parameters = names(translations.en);
  const localizations = {};
  for (const [code, locale] of Object.entries(locales)) {
    const raw = translations[code];
    if (typeof raw !== 'string') throw new Error(`${code}: missing native key ${key}`);
    if (names(raw).join(',') !== parameters.join(',')) {
      throw new Error(`${code}: different placeholders for native key ${key}`);
    }
    localizations[locale] = {
      stringUnit: {
        state: 'translated',
        value: raw.replace(placeholder, (_, name) => `%${parameters.indexOf(name) + 1}$@`),
      },
    };
  }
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
