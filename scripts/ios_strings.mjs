#!/usr/bin/env node
import { readFile, writeFile } from 'node:fs/promises';
import { appShortcuts, siriStrings } from './ios_siri.mjs';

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
  'native.auth.pairFooter': {
    en: 'Open Settings on your Soundsible station to show a pairing QR code, or sign in with your account.',
    es: 'Abre Ajustes en tu estación Soundsible para mostrar el código QR de enlace, o inicia sesión con tu cuenta.',
    fr: 'Ouvrez les Réglages sur votre station Soundsible pour afficher le code QR, ou connectez-vous.',
    zh: '在你的 Soundsible 站点打开设置以显示配对二维码，或使用账号登录。',
  },
  'native.auth.manualHeader': {
    en: 'Device token',
    es: 'Token del dispositivo',
    fr: 'Jeton d’appareil',
    zh: '设备令牌',
  },
  'native.auth.manualFooter': {
    en: 'Use this for headless stations that cannot display a pairing sheet.',
    es: 'Úsalo en estaciones sin interfaz gráfica que no muestran código de enlace.',
    fr: 'Utilisez cette option pour les stations sans écran.',
    zh: '适用于无法显示配对页面的无界面站点。',
  },
  'native.auth.manualConnect': {
    en: 'Connect',
    es: 'Conectar',
    fr: 'Connecter',
    zh: '连接',
  },
  'native.auth.invalidQR': {
    en: 'That code is not a Soundsible pairing or invite link.',
    es: 'Ese código no es un enlace de enlace ni una invitación de Soundsible.',
    fr: 'Ce code n’est pas un lien d’association ou d’invitation Soundsible.',
    zh: '该二维码不是有效的 Soundsible 配对或邀请链接。',
  },
  'native.auth.inviteToken': {
    en: 'Invitation code or URL',
    es: 'Código o enlace de invitación',
    fr: 'Code ou lien d’invitation',
    zh: '邀请码或链接',
  },
  'native.auth.inviteVerify': {
    en: 'Verify invitation',
    es: 'Comprobar invitación',
    fr: 'Vérifier l’invitation',
    zh: '验证邀请',
  },
  'native.auth.inviteValid': {
    en: 'Invitation valid. Choose a username and password.',
    es: 'Invitación válida. Elige un usuario y contraseña.',
    fr: 'Invitation valide. Choisissez un identifiant et un mot de passe.',
    zh: '邀请有效，请设置用户名和密码。',
  },
  'native.playback.musicSpeed': {
    en: 'Music speed',
    es: 'Velocidad de música',
    fr: 'Vitesse musicale',
    zh: '音乐倍速',
  },
  'native.playback.podcastSpeed': {
    en: 'Podcast speed',
    es: 'Velocidad de pódcasts',
    fr: 'Vitesse des podcasts',
    zh: '播客倍速',
  },
  'native.playback.crossfade': {
    en: 'Crossfade',
    es: 'Fundido cruzado',
    fr: 'Fondu enchaîné',
    zh: '交叉淡入淡出',
  },
  'native.playback.reduceMotion': {
    en: 'Reduce motion',
    es: 'Reducir movimiento',
    fr: 'Réduire les animations',
    zh: '减弱动态效果',
  },
  'native.playback.largerTapTargets': {
    en: 'Larger controls',
    es: 'Controles más grandes',
    fr: 'Contrôles agrandis',
    zh: '更大触控区域',
  },
  'native.playback.seconds': {
    en: '{n} s',
    es: '{n} s',
    fr: '{n} s',
    zh: '{n} 秒',
  },
  'native.playback.off': {
    en: 'Off',
    es: 'Desactivado',
    fr: 'Désactivé',
    zh: '关闭',
  },
  'native.playback.on': {
    en: 'On',
    es: 'Activado',
    fr: 'Activé',
    zh: '开启',
  },
  'native.offline.title': {
    en: 'Offline downloads',
    es: 'Descargas sin conexión',
    fr: 'Téléchargements hors ligne',
    zh: '离线下载',
  },
  'native.offline.removeAll': {
    en: 'Remove all downloads',
    es: 'Eliminar todas las descargas',
    fr: 'Tout supprimer',
    zh: '移除全部下载',
  },
  'native.offline.removeAllConfirm': {
    en: 'Remove all offline downloads?',
    es: '¿Eliminar todas las descargas sin conexión?',
    fr: 'Supprimer tous les téléchargements hors ligne ?',
    zh: '要移除全部离线下载吗？',
  },
  'native.offline.removeAllNote': {
    en: 'This also cancels transfers in progress.',
    es: 'Esto también cancela las transferencias en curso.',
    fr: 'Cela annule aussi les transferts en cours.',
    zh: '这也会取消正在进行的传输。',
  },
  'native.offline.removeFailed': {
    en: 'Could not remove offline downloads',
    es: 'No se pudieron eliminar las descargas sin conexión',
    fr: 'Impossible de supprimer les téléchargements hors ligne',
    zh: '无法移除离线下载',
  },
  'native.offline.noLimit': {
    en: 'No limit',
    es: 'Sin límite',
    fr: 'Illimité',
    zh: '无限制',
  },
  'native.offline.inProgress': {
    en: 'In progress',
    es: 'En curso',
    fr: 'En cours',
    zh: '进行中',
  },
  'native.offline.failed': {
    en: 'Failed',
    es: 'Con error',
    fr: 'Échec',
    zh: '失败',
  },
  'native.offline.ready': {
    en: 'Available offline',
    es: 'Disponible sin conexión',
    fr: 'Disponible hors ligne',
    zh: '可离线播放',
  },
  'native.offline.empty': {
    en: 'No offline downloads',
    es: 'No hay descargas sin conexión',
    fr: 'Aucun téléchargement hors ligne',
    zh: '暂无离线下载',
  },
  'native.offline.downloading': {
    en: 'Downloading',
    es: 'Descargando',
    fr: 'Téléchargement',
    zh: '正在下载',
  },
  'native.offline.preparing': {
    en: 'Preparing download',
    es: 'Preparando descarga',
    fr: 'Préparation du téléchargement',
    zh: '正在准备下载',
  },
  'native.offline.remove': {
    en: 'Remove',
    es: 'Eliminar',
    fr: 'Supprimer',
    zh: '移除',
  },
  'native.offline.cancel': {
    en: 'Cancel download',
    es: 'Cancelar descarga',
    fr: 'Annuler le téléchargement',
    zh: '取消下载',
  },
  'native.offline.multiCollection': {
    en: 'Requested by multiple collections',
    es: 'Solicitado por varias colecciones',
    fr: 'Demandé par plusieurs collections',
    zh: '被多个合集引用',
  },
  'native.offline.retryPrompt': {
    en: 'Make the collection available offline again to retry.',
    es: 'Vuelve a marcar la colección para uso sin conexión e inténtalo de nuevo.',
    fr: 'Rendez la collection disponible hors ligne pour réessayer.',
    zh: '请重新将合集设为离线可用后重试。',
  },
  'native.offline.storageNote': {
    en: 'The storage limit applies to copies without collection pins.',
    es: 'El límite se aplica a copias sin anclar en colecciones.',
    fr: 'La limite s’applique aux copies sans épinglage de collection.',
    zh: '存储上限仅适用于未固定在合集中的缓存副本。',
  },
  'native.maintenance.loudness': {
    en: 'Loudness measurement',
    es: 'Medición de sonoridad',
    fr: 'Mesure de sonie',
    zh: '响度测量',
  },
  'native.maintenance.measured': {
    en: 'Measured',
    es: 'Medidos',
    fr: 'Mesurés',
    zh: '已测量',
  },
  'native.maintenance.pending': {
    en: 'Pending',
    es: 'Pendientes',
    fr: 'En attente',
    zh: '待处理',
  },
  'native.maintenance.unmeasurable': {
    en: 'Unmeasurable',
    es: 'No medibles',
    fr: 'Non mesurables',
    zh: '无法测量',
  },
  'native.maintenance.failed': {
    en: 'Failed',
    es: 'Fallidos',
    fr: 'Échecs',
    zh: '失败',
  },
  'native.maintenance.dryRun': {
    en: 'Dry run',
    es: 'Simulación',
    fr: 'Simulation',
    zh: '空运行检查',
  },
  'native.maintenance.scanProgress': {
    en: '{processed} / {total}',
    es: '{processed} / {total}',
    fr: '{processed} / {total}',
    zh: '{processed} / {total}',
  },
  'native.migration.jobs': {
    en: 'Import jobs',
    es: 'Tareas de importación',
    fr: 'Tâches d’importation',
    zh: '导入任务',
  },
  'native.migration.start': {
    en: 'Start import',
    es: 'Iniciar importación',
    fr: 'Démarrer l’importation',
    zh: '开始导入',
  },
  'native.migration.pause': {
    en: 'Pause',
    es: 'Pausar',
    fr: 'Mettre en pause',
    zh: '暂停',
  },
  'native.migration.resume': {
    en: 'Resume',
    es: 'Reanudar',
    fr: 'Reprendre',
    zh: '恢复',
  },
  'native.migration.cancel': {
    en: 'Cancel job',
    es: 'Cancelar tarea',
    fr: 'Annuler la tâche',
    zh: '取消任务',
  },
  'native.migration.includeLibrary': {
    en: 'Include liked songs',
    es: 'Incluir canciones guardadas',
    fr: 'Inclure les titres aimés',
    zh: '包含喜欢的歌曲',
  },
  'native.migration.playlists': {
    en: 'Playlists',
    es: 'Listas de reproducción',
    fr: 'Playlists',
    zh: '歌单',
  },
  'native.migration.reviewTracks': {
    en: 'Needs review',
    es: 'Pendiente de revisión',
    fr: 'À vérifier',
    zh: '需要确认',
  },
  'native.migration.skipTrack': {
    en: 'Skip track',
    es: 'Omitir pista',
    fr: 'Ignorer le titre',
    zh: '跳过曲目',
  },
  'native.migration.useMatch': {
    en: 'Use match',
    es: 'Usar coincidencia',
    fr: 'Choisir cette correspondance',
    zh: '使用此匹配',
  },
  'native.migration.emptyNote': {
    en: 'Upload an export archive (.json, .zip, or .csv) from Spotify or YouTube Music to start.',
    es: 'Sube un archivo de exportación (.json, .zip o .csv) de Spotify o YouTube Music.',
    fr: 'Importez une archive (.json, .zip ou .csv) depuis Spotify ou YouTube Music.',
    zh: '上传从 Spotify 或 YouTube Music 导出的文件（.json、.zip 或 .csv）即可开始。',
  },
  'native.devices.unpairTitle': {
    en: 'Unpair this device?',
    es: '¿Desenlazar este dispositivo?',
    fr: 'Dissocier cet appareil ?',
    zh: '取消配对此设备？',
  },
  'native.devices.unpairAction': {
    en: 'Unpair',
    es: 'Desenlazar',
    fr: 'Dissocier',
    zh: '取消配对',
  },
  'native.devices.unpairNote': {
    en: 'Downloaded music stays on this phone and is tied to this pairing.',
    es: 'La música descargada permanece en este teléfono vinculada a este enlace.',
    fr: 'La musique téléchargée reste sur cet iPhone tant que l’association est conservée.',
    zh: '已下载的音乐仍会保留在此设备上，并与当前配对关联。',
  },
  'native.devices.createSession': {
    en: 'New pairing code',
    es: 'Nuevo código de enlace',
    fr: 'Nouveau code d’association',
    zh: '生成新配对码',
  },
  'native.devices.autoConfirm': {
    en: 'Auto-confirm scan',
    es: 'Confirmar al escanear',
    fr: 'Confirmation automatique',
    zh: '扫码自动确认',
  },
  'native.users.create': {
    en: 'Create user',
    es: 'Crear usuario',
    fr: 'Créer un utilisateur',
    zh: '创建用户',
  },
  'native.users.revokeSessions': {
    en: 'Sign out all devices',
    es: 'Cerrar sesiones en todos los dispositivos',
    fr: 'Déconnecter tous les appareils',
    zh: '注销所有设备',
  },
  'native.users.invites': {
    en: 'Active invitations',
    es: 'Invitaciones activas',
    fr: 'Invitations actives',
    zh: '有效邀请',
  },
  'native.users.revokeInvite': {
    en: 'Revoke invitation',
    es: 'Revocar invitación',
    fr: 'Révoquer l’invitation',
    zh: '撤销邀请',
  },
  'native.downloads.stationLogs': {
    en: 'Station activity',
    es: 'Actividad de la estación',
    fr: 'Activité de la station',
    zh: '站点日志',
  },
  'native.downloads.emptyLogs': {
    en: 'No recent log output',
    es: 'Sin registros recientes',
    fr: 'Aucune activité récente',
    zh: '暂无日志输出',
  },
  'native.scrobble.pendingCount': {
    en: '{n} queued',
    es: '{n} en cola',
    fr: '{n} en file',
    zh: '{n} 条待发送',
  },
  'native.settings.reloadStation': {
    en: 'Reload station session',
    es: 'Recargar sesión',
    fr: 'Recharger la session',
    zh: '重新加载站点会话',
  },
  'native.nav.search': {
    en: 'Search',
    es: 'Buscar',
    fr: 'Rechercher',
    zh: '搜索',
  },
  'native.nav.more': {
    en: 'More',
    es: 'Más',
    fr: 'Plus',
    zh: '更多',
  },
  'native.offline.saveCollection': {
    en: 'Download for offline',
    es: 'Descargar sin conexión',
    fr: 'Télécharger hors ligne',
    zh: '离线下载',
  },
  'native.offline.removeCollection': {
    en: 'Remove offline downloads',
    es: 'Eliminar descargas sin conexión',
    fr: 'Supprimer les téléchargements hors ligne',
    zh: '移除离线下载',
  },
  'native.podcasts.skipBack': {
    en: 'Skip back',
    es: 'Retroceder',
    fr: 'Reculer',
    zh: '快退',
  },
  'native.podcasts.skipForward': {
    en: 'Skip forward',
    es: 'Avanzar',
    fr: 'Avancer',
    zh: '快进',
  },
  'native.selection.select': {
    en: 'Select',
    es: 'Seleccionar',
    fr: 'Sélectionner',
    zh: '选择',
  },
  'native.selection.selectAll': {
    en: 'Select all',
    es: 'Seleccionar todo',
    fr: 'Tout sélectionner',
    zh: '全选',
  },
  'native.selection.clear': {
    en: 'Clear selection',
    es: 'Borrar selección',
    fr: 'Effacer la sélection',
    zh: '清除选择',
  },
  'native.selection.selectedCount': {
    en: '{count} selected',
    es: '{count} seleccionadas',
    fr: '{count} sélectionnées',
    zh: '已选 {count} 首',
  },
  'native.selection.addToPlaylistCount': {
    en: 'Add {count} songs to playlist',
    es: 'Añadir {count} canciones a la lista',
    fr: 'Ajouter {count} titres à la playlist',
    zh: '将 {count} 首歌曲添加到播放列表',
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

for (const key of Object.keys(siriStrings)) {
  if (key in nativeStrings) throw new Error(`native key ${key} is defined twice`);
}
for (const [key, translations] of Object.entries({ ...nativeStrings, ...siriStrings })) {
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

// App Shortcuts: the phrase catalogue and the provider whose English phrases
// are its keys (see scripts/ios_siri.mjs).
const phraseToken = /\{([a-zA-Z][a-zA-Z0-9_]*)\}/g;
const phraseStrings = {};
const swiftShortcuts = [];
const catalogueTokens = (value) => value.replace(phraseToken, (_, name) => (name === 'app' ? '${applicationName}' : `\${${name}}`));
const swiftTokens = (value) => value.replace(phraseToken, (_, name) => (name === 'app' ? '\\(.applicationName)' : `\\(\\.$${name})`));
if (appShortcuts.length > 10) throw new Error('Apple allows at most 10 App Shortcuts');
for (const shortcut of appShortcuts) {
  if (!(shortcut.title in siriStrings)) throw new Error(`${shortcut.intent}: unknown title ${shortcut.title}`);
  const swiftPhrases = [];
  for (const phrase of shortcut.phrases) {
    const tokens = names(phrase.en);
    const parameters = tokens.filter((token) => token !== 'app');
    if (!tokens.includes('app')) throw new Error(`${shortcut.intent}: "${phrase.en}" does not name the app`);
    if (parameters.length > 1 || (parameters.length === 1 && parameters[0] !== shortcut.parameter)) {
      throw new Error(`${shortcut.intent}: "${phrase.en}" may only use {${shortcut.parameter ?? 'app'}}`);
    }
    const key = catalogueTokens(phrase.en);
    if (key in phraseStrings) throw new Error(`phrase "${phrase.en}" is used twice`);
    const localizations = {};
    for (const [code, locale] of Object.entries(locales)) {
      const value = phrase[code];
      if (typeof value !== 'string') throw new Error(`${code}: missing phrase for "${phrase.en}"`);
      if (names(value).join(',') !== tokens.join(',')) throw new Error(`${code}: different tokens in "${value}"`);
      localizations[locale] = { stringUnit: { state: 'translated', value: catalogueTokens(value) } };
    }
    phraseStrings[key] = { extractionState: 'manual', localizations };
    if (phrase.en.includes('"') || phrase.en.includes('\\')) throw new Error(`"${phrase.en}" needs escaping`);
    swiftPhrases.push(`                "${swiftTokens(phrase.en)}",`);
  }
  swiftShortcuts.push([
    '        AppShortcut(',
    `            intent: ${shortcut.intent}(),`,
    '            phrases: [',
    ...swiftPhrases,
    '            ],',
    `            shortTitle: LocalizedStringResource("${shortcut.title}", table: "Station"),`,
    `            systemImageName: "${shortcut.symbol}"`,
    '        )',
  ].join('\n'));
}
const providerSource = `// Generated by scripts/ios_strings.mjs from scripts/ios_siri.mjs. Do not edit.

import AppIntents

/// The phrases Siri answers to without any setup. Their translations are in
/// AppShortcuts.xcstrings, keyed by the English phrase.
nonisolated struct SoundsibleShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
${swiftShortcuts.join('\n')}
    }
}
`;

const outputs = [
  [new URL('../ios/App/Resources/Station.xcstrings', import.meta.url),
    JSON.stringify({ sourceLanguage: 'en', strings, version: '1.0' }, null, 2) + '\n'],
  [new URL('../ios/App/Resources/AppShortcuts.xcstrings', import.meta.url),
    JSON.stringify({ sourceLanguage: 'en', strings: phraseStrings, version: '1.0' }, null, 2) + '\n'],
  [new URL('../ios/App/Services/Siri/SoundsibleShortcuts.swift', import.meta.url), providerSource],
];
if (process.argv[2] === '--write') {
  for (const [path, expected] of outputs) await writeFile(path, expected);
} else if (process.argv[2] === '--check') {
  for (const [path, expected] of outputs) {
    const current = await readFile(path, 'utf8').catch(() => '');
    if (current !== expected) {
      console.error(`${path.pathname.split('/').pop()} is stale. Run node scripts/ios_strings.mjs --write.`);
      process.exitCode = 1;
    }
  }
} else {
  console.error('Usage: node scripts/ios_strings.mjs --check|--write');
  process.exitCode = 2;
}
