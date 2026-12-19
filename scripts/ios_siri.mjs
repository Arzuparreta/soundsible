// Siri on iOS: the sentences the app speaks and the phrases that run it.
//
// `scripts/ios_strings.mjs` reads this module and writes three files from it:
// the `native.siri.*` keys of `Station.xcstrings`, the localized phrases of
// `AppShortcuts.xcstrings`, and `SoundsibleShortcuts.swift`, whose English
// phrases are the keys of that catalogue. Generating both sides keeps a
// translated phrase from silently losing its English twin, which is how an
// App Shortcut stops answering in one language.
//
// In a phrase, {app} is the app's name and {name} is the shortcut's single
// parameter, written as the intent property it fills. Apple allows at most
// ten App Shortcuts, one parameter per phrase, and every phrase must contain
// the app's name. Answers are spoken, mostly in a car: keep them short and
// never ask the listener to pick up the phone.

export const siriStrings = {
  // Action titles (Shortcuts app, Siri suggestions).
  'native.siri.playPlaylist': {
    en: 'Play a playlist', es: 'Poner una lista', fr: 'Lire une playlist', zh: '播放歌单',
  },
  'native.siri.playArtist': {
    en: 'Play an artist', es: 'Poner un artista', fr: 'Écouter un artiste', zh: '播放歌手',
  },
  'native.siri.playAlbum': {
    en: 'Play an album', es: 'Poner un disco', fr: 'Lire un album', zh: '播放专辑',
  },
  'native.siri.playShelf': {
    en: 'Play from your library', es: 'Poner de tu biblioteca', fr: 'Lire depuis votre bibliothèque', zh: '播放音乐库',
  },
  'native.siri.continue': {
    en: 'Keep listening', es: 'Seguir escuchando', fr: 'Reprendre l’écoute', zh: '继续收听',
  },
  'native.siri.latestEpisode': {
    en: 'Play the latest episode', es: 'Poner el último episodio', fr: 'Lire le dernier épisode', zh: '播放最新一期',
  },
  'native.siri.search': {
    en: 'Search and play', es: 'Buscar y poner', fr: 'Chercher et lire', zh: '搜索并播放',
  },
  'native.siri.radio': {
    en: 'Start a radio', es: 'Poner una radio', fr: 'Lancer une radio', zh: '开启电台',
  },
  'native.siri.dj': {
    en: 'Start DJ mode', es: 'Activar el modo DJ', fr: 'Lancer le mode DJ', zh: '开启 DJ 模式',
  },
  'native.siri.favourite': {
    en: 'Like this song', es: 'Me gusta esta canción', fr: 'Aimer ce titre', zh: '收藏这首歌',
  },
  'native.siri.addToPlaylist': {
    en: 'Add this song to a playlist', es: 'Añadir esta canción a una lista', fr: 'Ajouter ce titre à une playlist', zh: '把这首歌加入歌单',
  },
  'native.siri.pause': {
    en: 'Pause', es: 'Pausar', fr: 'Mettre en pause', zh: '暂停',
  },
  'native.siri.next': {
    en: 'Next song', es: 'Siguiente canción', fr: 'Titre suivant', zh: '下一首',
  },
  'native.siri.previous': {
    en: 'Previous song', es: 'Canción anterior', fr: 'Titre précédent', zh: '上一首',
  },
  'native.siri.shuffle': {
    en: 'Shuffle', es: 'Aleatorio', fr: 'Lecture aléatoire', zh: '随机播放',
  },
  'native.siri.sleep': {
    en: 'Sleep timer', es: 'Temporizador de apagado', fr: 'Minuteur de veille', zh: '睡眠定时',
  },

  // The Siri section of the playback settings.
  'native.siri.settingsTitle': {
    en: 'Siri & Shortcuts', es: 'Siri y Atajos', fr: 'Siri et Raccourcis', zh: 'Siri 与快捷指令',
  },
  'native.siri.settingsFooter': {
    en: 'Say these to Siri, in the car too. The Shortcuts app lists every Soundsible action, for automations such as resuming playback when CarPlay connects.',
    es: 'Díselas a Siri, también en el coche. La app Atajos muestra todas las acciones de Soundsible, para automatizaciones como seguir escuchando al conectar CarPlay.',
    fr: 'Dites-les à Siri, en voiture aussi. L\u2019app Raccourcis liste toutes les actions de Soundsible, pour des automatisations comme reprendre la lecture quand CarPlay se connecte.',
    zh: '可以对 Siri 说这些话，在车里也可以。快捷指令 App 列出了 Soundsible 的所有操作，可用于自动化，例如连接 CarPlay 时继续播放。',
  },

  // Entities and parameters.
  'native.siri.entity.playlist': { en: 'Playlist', es: 'Lista', fr: 'Playlist', zh: '歌单' },
  'native.siri.entity.artist': { en: 'Artist', es: 'Artista', fr: 'Artiste', zh: '歌手' },
  'native.siri.entity.album': { en: 'Album', es: 'Disco', fr: 'Album', zh: '专辑' },
  'native.siri.entity.show': { en: 'Podcast', es: 'Podcast', fr: 'Podcast', zh: '播客' },
  'native.siri.param.shuffle': { en: 'Shuffle', es: 'Aleatorio', fr: 'Aléatoire', zh: '随机' },
  'native.siri.param.query': { en: 'What to play', es: 'Qué poner', fr: 'Quoi écouter', zh: '要播放的内容' },
  'native.siri.param.minutes': { en: 'Minutes', es: 'Minutos', fr: 'Minutes', zh: '分钟' },
  'native.siri.askQuery': {
    en: 'What do you want to listen to?', es: '¿Qué quieres escuchar?', fr: 'Que voulez-vous écouter ?', zh: '你想听什么？',
  },

  // Library shelves, as they are said inside a phrase ("Play my favourites").
  'native.siri.shelf.type': { en: 'Library', es: 'Biblioteca', fr: 'Bibliothèque', zh: '音乐库' },
  'native.siri.shelf.favourites': { en: 'my favourites', es: 'mis favoritos', fr: 'mes favoris', zh: '我的收藏' },
  'native.siri.shelf.favouritesAlt': { en: 'my liked songs', es: 'mis me gusta', fr: 'mes titres aimés', zh: '我喜欢的歌' },
  'native.siri.shelf.library': { en: 'my library', es: 'mi biblioteca', fr: 'ma bibliothèque', zh: '我的音乐库' },
  'native.siri.shelf.libraryAlt': { en: 'all my music', es: 'toda mi música', fr: 'toute ma musique', zh: '我所有的音乐' },
  'native.siri.shelf.downloads': { en: 'my downloads', es: 'mis descargas', fr: 'mes téléchargements', zh: '我的下载' },
  'native.siri.shelf.downloadsAlt': {
    en: 'my downloaded music', es: 'la música descargada', fr: 'la musique téléchargée', zh: '已下载的音乐',
  },

  // Spoken answers.
  'native.siri.notPaired': {
    en: 'Soundsible isn’t connected to your station yet.',
    es: 'Soundsible aún no está conectado a tu estación.',
    fr: 'Soundsible n’est pas encore connecté à votre station.',
    zh: 'Soundsible 还没有连接到你的站点。',
  },
  'native.siri.notFound': {
    en: 'I couldn’t find that in your library.',
    es: 'No lo encuentro en tu biblioteca.',
    fr: 'Je ne le trouve pas dans votre bibliothèque.',
    zh: '在你的音乐库里找不到。',
  },
  'native.siri.nothingToPlay': {
    en: 'There’s nothing to play there.',
    es: 'Ahí no hay nada que poner.',
    fr: 'Il n’y a rien à écouter ici.',
    zh: '这里没有可以播放的内容。',
  },
  'native.siri.nowPlaying': {
    en: 'Playing {title}.', es: 'Sonando {title}.', fr: 'Lecture de {title}.', zh: '正在播放{title}。',
  },
  'native.siri.playingCollection': {
    en: 'Playing {title}.', es: 'Poniendo {title}.', fr: 'Lecture de {title}.', zh: '正在播放{title}。',
  },
  'native.siri.stationUnreachable': {
    en: 'Your station can’t be reached right now.',
    es: 'Ahora mismo no se puede llegar a tu estación.',
    fr: 'Votre station est injoignable pour le moment.',
    zh: '现在无法连接到你的站点。',
  },
  'native.siri.playbackFailed': {
    en: 'That couldn’t start playing.',
    es: 'No se ha podido empezar a reproducir.',
    fr: 'La lecture n’a pas pu démarrer.',
    zh: '无法开始播放。',
  },
  'native.siri.radioStarted': {
    en: 'Starting a radio from {title}.',
    es: 'Poniendo una radio a partir de {title}.',
    fr: 'Lancement d’une radio à partir de {title}.',
    zh: '正在根据{title}开启电台。',
  },
  'native.siri.djStarted': {
    en: 'DJ mode is on.', es: 'Modo DJ activado.', fr: 'Le mode DJ est activé.', zh: 'DJ 模式已开启。',
  },
  'native.siri.unavailable': {
    en: 'That isn’t available on your station.',
    es: 'Eso no está disponible en tu estación.',
    fr: 'Ce n’est pas disponible sur votre station.',
    zh: '你的站点不支持这项操作。',
  },
  'native.siri.readOnly': {
    en: 'This iPhone can play your library but not change it.',
    es: 'Este iPhone puede reproducir tu biblioteca, pero no modificarla.',
    fr: 'Cet iPhone peut lire votre bibliothèque, mais pas la modifier.',
    zh: '这台 iPhone 可以播放你的资料库，但不能修改它。',
  },
  'native.siri.nothingPlaying': {
    en: 'Nothing is playing right now.',
    es: 'Ahora mismo no suena nada.',
    fr: 'Rien n’est en cours de lecture.',
    zh: '现在没有在播放。',
  },
  'native.siri.alreadyFavourite': {
    en: '{title} is already in your favourites.',
    es: '{title} ya está en tus favoritos.',
    fr: '{title} est déjà dans vos favoris.',
    zh: '{title}已经在你的收藏里了。',
  },
  'native.siri.favourited': {
    en: 'Added {title} to your favourites.',
    es: 'He añadido {title} a tus favoritos.',
    fr: '{title} a été ajouté à vos favoris.',
    zh: '已把{title}加入收藏。',
  },
  'native.siri.addedToPlaylist': {
    en: 'Added {title} to {playlist}.',
    es: 'He añadido {title} a {playlist}.',
    fr: '{title} a été ajouté à {playlist}.',
    zh: '已把{title}加入{playlist}。',
  },
  'native.siri.paused': { en: 'Paused.', es: 'En pausa.', fr: 'En pause.', zh: '已暂停。' },
  'native.siri.endOfQueue': {
    en: 'That’s the end of the queue.',
    es: 'No hay más canciones en la cola.',
    fr: 'C’est la fin de la file d’attente.',
    zh: '队列已经播完了。',
  },
  'native.siri.shuffleOn': {
    en: 'Shuffle is on.', es: 'Aleatorio activado.', fr: 'Lecture aléatoire activée.', zh: '已开启随机播放。',
  },
  'native.siri.shuffleOff': {
    en: 'Shuffle is off.', es: 'Aleatorio desactivado.', fr: 'Lecture aléatoire désactivée.', zh: '已关闭随机播放。',
  },
  'native.siri.sleepSet': {
    en: 'Playback will stop in {minutes} minutes.',
    es: 'La música se parará dentro de {minutes} minutos.',
    fr: 'La lecture s’arrêtera dans {minutes} minutes.',
    zh: '将在{minutes}分钟后停止播放。',
  },
};

// The App Shortcuts, in the order the Shortcuts app shows them.
export const appShortcuts = [
  {
    intent: 'PlayPlaylistIntent',
    parameter: 'playlist',
    title: 'native.siri.playPlaylist',
    symbol: 'music.note.list',
    phrases: [
      { en: 'Play {playlist} on {app}', es: 'Pon {playlist} en {app}', fr: 'Mets {playlist} sur {app}', zh: '用{app}播放{playlist}' },
      {
        en: 'Play the playlist {playlist} on {app}', es: 'Pon la lista {playlist} en {app}',
        fr: 'Lance la playlist {playlist} sur {app}', zh: '在{app}播放歌单{playlist}',
      },
      { en: 'Listen to {playlist} on {app}', es: 'Reproduce {playlist} en {app}', fr: 'Écoute {playlist} sur {app}', zh: '在{app}听{playlist}' },
    ],
  },
  {
    intent: 'PlayArtistIntent',
    parameter: 'artist',
    title: 'native.siri.playArtist',
    symbol: 'music.mic',
    phrases: [
      { en: 'Play {artist} on {app}', es: 'Pon a {artist} en {app}', fr: 'Mets {artist} sur {app}', zh: '用{app}播放{artist}的歌' },
      {
        en: 'Play music by {artist} on {app}', es: 'Pon música de {artist} en {app}',
        fr: 'Mets de la musique de {artist} sur {app}', zh: '在{app}播放{artist}的音乐',
      },
    ],
  },
  {
    intent: 'PlayAlbumIntent',
    parameter: 'album',
    title: 'native.siri.playAlbum',
    symbol: 'square.stack',
    phrases: [
      { en: 'Play the album {album} on {app}', es: 'Pon el disco {album} en {app}', fr: 'Mets l\'album {album} sur {app}', zh: '在{app}播放专辑{album}' },
      { en: 'Play the record {album} on {app}', es: 'Pon el álbum {album} en {app}', fr: 'Lance l\'album {album} sur {app}', zh: '用{app}播放专辑{album}' },
    ],
  },
  {
    intent: 'PlayShelfIntent',
    parameter: 'shelf',
    title: 'native.siri.playShelf',
    symbol: 'heart',
    phrases: [
      { en: 'Play {shelf} on {app}', es: 'Pon {shelf} en {app}', fr: 'Mets {shelf} sur {app}', zh: '用{app}播放{shelf}' },
      { en: 'Shuffle {shelf} on {app}', es: 'Pon {shelf} en aleatorio en {app}', fr: 'Mélange {shelf} sur {app}', zh: '在{app}随机播放{shelf}' },
    ],
  },
  {
    intent: 'ContinueListeningIntent',
    title: 'native.siri.continue',
    symbol: 'play.circle',
    phrases: [
      { en: 'Keep listening on {app}', es: 'Sigue escuchando en {app}', fr: 'Continue l\'écoute sur {app}', zh: '在{app}继续收听' },
      { en: 'Play music on {app}', es: 'Pon música en {app}', fr: 'Mets de la musique sur {app}', zh: '用{app}放音乐' },
      { en: 'Resume {app}', es: 'Continúa {app}', fr: 'Reprends {app}', zh: '继续播放{app}' },
    ],
  },
  {
    intent: 'PlayLatestEpisodeIntent',
    parameter: 'show',
    title: 'native.siri.latestEpisode',
    symbol: 'mic',
    phrases: [
      {
        en: 'Play the latest episode of {show} on {app}', es: 'Pon el último episodio de {show} en {app}',
        fr: 'Mets le dernier épisode de {show} sur {app}', zh: '在{app}播放{show}的最新一期',
      },
      { en: 'Play the podcast {show} on {app}', es: 'Pon el podcast {show} en {app}', fr: 'Mets le podcast {show} sur {app}', zh: '在{app}播放播客{show}' },
    ],
  },
  {
    intent: 'SearchAndPlayIntent',
    title: 'native.siri.search',
    symbol: 'magnifyingglass',
    phrases: [
      { en: 'Search {app}', es: 'Busca en {app}', fr: 'Cherche sur {app}', zh: '在{app}搜索' },
      { en: 'Find a song on {app}', es: 'Busca una canción en {app}', fr: 'Trouve une chanson sur {app}', zh: '在{app}找一首歌' },
    ],
  },
  {
    intent: 'StartRadioIntent',
    title: 'native.siri.radio',
    symbol: 'dot.radiowaves.left.and.right',
    phrases: [
      { en: 'Start a radio on {app}', es: 'Pon una radio en {app}', fr: 'Lance une radio sur {app}', zh: '在{app}开启电台' },
      { en: 'Play more like this on {app}', es: 'Pon música parecida en {app}', fr: 'Mets des titres similaires sur {app}', zh: '在{app}播放类似的歌' },
    ],
  },
  {
    intent: 'FavouriteCurrentSongIntent',
    title: 'native.siri.favourite',
    symbol: 'heart.fill',
    phrases: [
      { en: 'I like this song on {app}', es: 'Me gusta esta canción en {app}', fr: 'J\'aime cette chanson sur {app}', zh: '在{app}收藏这首歌' },
      { en: 'Save this song on {app}', es: 'Guarda esta canción en {app}', fr: 'Ajoute ce titre aux favoris sur {app}', zh: '在{app}把这首歌加入收藏' },
    ],
  },
  {
    intent: 'StartDjIntent',
    title: 'native.siri.dj',
    symbol: 'waveform',
    phrases: [
      { en: 'Start DJ mode on {app}', es: 'Activa el modo DJ en {app}', fr: 'Lance le mode DJ sur {app}', zh: '在{app}开启DJ模式' },
      { en: 'Let {app} DJ', es: 'Pon el DJ de {app}', fr: 'Lance le DJ de {app}', zh: '让{app}当DJ' },
    ],
  },
];
