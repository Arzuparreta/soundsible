"""
Data models for tracks, playlists, and library metadata.

This module defines the core data structures used throughout the platform
for representing music tracks, library organization, and synchronization.
"""

from copy import deepcopy
from dataclasses import dataclass, asdict, field, fields, replace
from typing import List, Dict, Iterator, Optional, Any
from enum import Enum
import json
import secrets
import uuid

from shared.refs import Ref
from shared.time_utils import utc_now_iso_naive


class StorageProvider(Enum):
    """Supported cloud storage providers."""
    CLOUDFLARE_R2 = "r2"
    BACKBLAZE_B2 = "b2"
    AWS_S3 = "s3"
    GENERIC_S3 = "generic"
    LOCAL = "local"


@dataclass
class Track:
    """
    Represents a single music track with metadata.
    
    Attributes:
        id: Unique identifier (UUID or Hash)
        title: Song title
        artist: Artist name
        album: Album name
        duration: Duration in seconds
        file_hash: SHA256 hash of the file
        original_filename: Original file name before upload
        file_size: Size in bytes
        bitrate: Bitrate in kbps (e.g., 320, 1411 for lossless)
        format: Audio format (mp3, flac, ogg, wav, etc.)
        album_artist: Common artist for the whole album (optional)
        cover_art_key: Optional S3 key or local path for cover art
        year: Release year (optional)
        genre: Music genre (optional)
        track_number: Track number in album (optional)
        is_local: Whether the track is stored locally (optional, defaults to False)
        local_path: Absolute path to the file if scanned locally (optional)
        musicbrainz_id: Unique MusicBrainz Recording ID (optional)
        isrc: International Standard Recording Code (optional)
    """
    id: str
    title: str
    artist: str
    album: str
    duration: int
    file_hash: str
    original_filename: str
    file_size: int
    bitrate: int
    format: str
    # Note: Fields with default values MUST come last
    album_artist: Optional[str] = None
    cover_art_key: Optional[str] = None
    year: Optional[int] = None
    genre: Optional[str] = None
    track_number: Optional[int] = None
    # Ordered performer names when the source provides real structure.  The
    # legacy ``artist`` display string remains the compatibility field; callers
    # must not try to recover this list by splitting punctuation in it.
    artists: Optional[List[str]] = None
    disc_number: Optional[int] = None
    disc_total: Optional[int] = None
    is_compilation: bool = False
    is_local: bool = False
    local_path: Optional[str] = None
    # Machine-local fingerprint for incremental folder scans. Like local_path,
    # this is canonical only in SQLite and never belongs in portable exports.
    local_mtime_ns: Optional[int] = None
    musicbrainz_id: Optional[str] = None
    isrc: Optional[str] = None
    cover_source: Optional[str] = None
    metadata_modified_by_user: bool = False
    youtube_id: Optional[str] = None
    # Podcast episodes stored as tracks (optional; default music)
    media_kind: Optional[str] = None  # "music" | "podcast_episode"
    podcast_feed_id: Optional[str] = None
    podcast_episode_guid: Optional[str] = None
    podcast_rss_url: Optional[str] = None
    audio_quality: str = "unknown"  # "unknown" | "lossy" | "lossless"
    # When this song entered the library, as naive UTC ISO-8601. Not when the
    # file was made, tagged or last touched: "recently added" is a question
    # about the library, and every other timestamp on a track answers a
    # different one. Optional because a library written before this field
    # existed has none; the engine backfills those once, from the audio file's
    # own mtime, rather than stamping them all with the moment of the upgrade.
    added_at: Optional[str] = None
    # Stable account-owned musical item; id above identifies the audio source.
    item_id: Optional[str] = None

    @staticmethod
    def generate_id() -> str:
        """Generate a unique track ID."""
        return str(uuid.uuid4())
    
    def to_dict(self) -> Dict[str, Any]:
        """Convert track to dictionary."""
        return asdict(self)
    
    def to_public_dict(self) -> Dict[str, Any]:
        """Detached portable metadata, excluding machine-local scan fields."""
        result = {}
        names = _PUBLIC_TRACK_FIELDS if type(self) is Track else (
            item.name for item in fields(self) if item.name not in {"local_path", "local_mtime_ns"})
        for name in names:
            value = getattr(self, name)
            # Track fields are scalars except structured performer names.
            # Copy mutable values without asdict's recursive work on scalars.
            if isinstance(value, (str, int, float, bool, type(None))):
                result[name] = value
            elif type(value) is list and all(type(item) is str for item in value):
                result[name] = value.copy()
            else:
                result[name] = deepcopy(value)
        return result

    @classmethod
    def from_dict(cls, data: Dict[str, Any]) -> 'Track':
        """Create Track from dictionary, filtering unknown keys."""
        field_names = _TRACK_FIELDS if cls is Track else {f.name for f in fields(cls)}
        filtered_data = {k: v for k, v in data.items() if k in field_names}
        return cls(**filtered_data)


_TRACK_FIELDS = frozenset(item.name for item in fields(Track))
#: `settings` key mapping each playlist name to its stable id. Playlists are
#: keyed by name everywhere else (`playlists`, `playlist_order`,
#: `playlist_covers`); the id is what a `playlist:<id>` Ref names, so it
#: survives a rename. It lives beside the other per-playlist settings so every
#: path that carries them — exports, deltas, fingerprints — carries it too.
PLAYLIST_IDS = "playlist_ids"


def _is_playlist_ref_id(value: Any) -> bool:
    try:
        Ref("playlist", value)
    except (TypeError, ValueError):
        return False
    return True


def assign_playlist_ids(names, settings: Dict[str, Any]) -> bool:
    """Give every playlist in ``names`` an id and forget ids of missing ones.

    An id, once given, never changes and is never reused. Returns whether
    ``settings`` changed.
    """
    stored = settings.get(PLAYLIST_IDS)
    current = stored if isinstance(stored, dict) else {}
    ids: Dict[str, str] = {}
    taken: set = set()
    for name in names:
        value = current.get(name)
        # Whole-library writes come from clients; keep only what can be a Ref.
        if _is_playlist_ref_id(value) and value not in taken:
            ids[name] = value
            taken.add(value)
    for name in names:
        if name not in ids:
            value = secrets.token_hex(8)
            while value in taken:
                value = secrets.token_hex(8)
            ids[name] = value
            taken.add(value)
    if ids == stored or (not ids and PLAYLIST_IDS not in settings):
        return False
    settings[PLAYLIST_IDS] = ids
    return True


PUBLIC_HEADER_FIELDS = ("version", "playlists", "settings", "last_updated",
                        "podcast_subscriptions", "podcast_episode_cache")
_PUBLIC_TRACK_FIELDS = tuple(item.name for item in fields(Track)
                             if item.name not in {"local_path", "local_mtime_ns"})


@dataclass
class PodcastSubscription:
    """Subscribed podcast feed (RSS). Serialized inside library.json."""
    id: str
    title: str
    author: str
    rss_url: str
    image_url: Optional[str] = None
    itunes_collection_id: Optional[str] = None

    def to_dict(self) -> Dict[str, Any]:
        return {k: v for k, v in asdict(self).items() if v is not None}

    @classmethod
    def from_dict(cls, data: Dict[str, Any]) -> "PodcastSubscription":
        import dataclasses
        field_names = {f.name for f in dataclasses.fields(cls)}
        filtered = {k: v for k, v in data.items() if k in field_names}
        return cls(**filtered)


def merge_podcast_subscriptions(
    remote: List[Dict[str, Any]],
    local: List[Dict[str, Any]],
) -> List[Dict[str, Any]]:
    """Union subscriptions by rss_url; remote wins on title/author when both exist."""
    by_url: Dict[str, Dict[str, Any]] = {}
    for s in local or []:
        if not isinstance(s, dict):
            continue
        u = (s.get("rss_url") or "").strip()
        if u:
            by_url[u] = dict(s)
    for s in remote or []:
        if not isinstance(s, dict):
            continue
        u = (s.get("rss_url") or "").strip()
        if not u:
            continue
        if u not in by_url:
            by_url[u] = dict(s)
        else:
            merged = {**by_url[u], **s}
            by_url[u] = merged
    return list(by_url.values())


@dataclass
class LibraryMetadata:
    """
    Represents the entire music library metadata.
    
    This is serialized to library.json and stored in the cloud bucket.
    All clients sync against this metadata file.
    """
    version: int
    tracks: List[Track]
    playlists: Dict[str, List[str]]  # Note: Playlist_name -> [track_ids]
    settings: Dict[str, Any]
    last_updated: str = field(default_factory=utc_now_iso_naive)
    podcast_subscriptions: List[Dict[str, Any]] = field(default_factory=list)
    # feed_id -> {"fetched_at": iso, "episodes": [ {...}, ... ]}
    podcast_episode_cache: Dict[str, Any] = field(default_factory=dict)
    
    def to_public_dict(self) -> Dict[str, Any]:
        """Build a detached payload shared by HTTP and portable JSON exports.

        Annotations and callers may mutate this snapshot without modifying the
        canonical model. Machine-local scan paths/fingerprints never travel.
        """
        return self._public_fields([track.to_public_dict() for track in self.tracks])

    def public_headers(self) -> Dict[str, Any]:
        """Detached public fields other than tracks, in `PUBLIC_HEADER_FIELDS` order.

        The one projection every consumer uses: responses, exports, the
        canonical save and its proofs.
        """
        return {
            "version": self.version,
            "playlists": deepcopy(self.playlists),
            "settings": deepcopy(self.settings),
            "last_updated": self.last_updated,
            "podcast_subscriptions": deepcopy(list(self.podcast_subscriptions)),
            "podcast_episode_cache": deepcopy(dict(self.podcast_episode_cache)),
        }

    def _public_fields(self, tracks: Any) -> Dict[str, Any]:
        # The public keys in document order: tracks come second.
        version, *rest = self.public_headers().items()
        return dict([version, ("tracks", tracks), *rest])

    def to_json(self, indent: int = 2) -> str:
        """Serialize portable library metadata to JSON."""
        return json.dumps(self.to_public_dict(), indent=indent)

    def iter_json(self, chunk: int = 128) -> Iterator[str]:
        """`to_json()` in pieces: the same text, without the whole document in memory.

        Header values are encoded as `to_json()` encodes them. Tracks are encoded
        `chunk` at a time and moved one indentation level deeper; JSON escapes
        newlines inside strings, so every newline in an encoded block is layout.
        """
        from shared.collection.library_json import encode_track_block
        tracks = list(self.tracks)
        for index, (key, value) in enumerate(self._public_fields(None).items()):
            yield ("{" if index == 0 else ",") + "\n  " + json.dumps(key) + ": "
            if key != "tracks":
                yield json.dumps(value, indent=2).replace("\n", "\n  ")
            elif not tracks:
                yield "[]"
            else:
                yield "["
                for offset in range(0, len(tracks), chunk):
                    block = [track.to_public_dict() for track in tracks[offset:offset + chunk]]
                    # `[\n  {...},\n  {...}\n]` without its brackets.
                    yield ("," if offset else "") + encode_track_block(block)
                yield "\n  ]"
        yield "\n}"

    @classmethod
    def from_dict(cls, data: Dict[str, Any]) -> 'LibraryMetadata':
        """
        Deserialize library metadata from dictionary.
        Ignore machine-local scan fields in portable metadata.
        """
        tracks = [
            Track.from_dict({**t, "local_path": None, "local_mtime_ns": None})
            for t in data.get("tracks", [])
        ]
        
        # Note: Handle migration from library_version (str) to version (int)
        raw_version = data.get("version")
        if raw_version is None:
            raw_version = data.get("library_version", "1")
            
        try:
            version = int(raw_version)
        except (ValueError, TypeError):
            version = 1
            
        subs = data.get("podcast_subscriptions")
        if not isinstance(subs, list):
            subs = []
        cache = data.get("podcast_episode_cache")
        if not isinstance(cache, dict):
            cache = {}
        return cls(
            version=version,
            tracks=tracks,
            playlists=data.get("playlists", {}),
            settings=data.get("settings", {}),
            last_updated=data.get("last_updated", utc_now_iso_naive()),
            podcast_subscriptions=subs,
            podcast_episode_cache=cache,
        )
    
    @classmethod
    def from_json(cls, json_str: str) -> 'LibraryMetadata':
        """
        Deserialize library metadata from JSON string.
        Returns empty library on decode error or empty/corrupt content.
        """
        try:
            data = json.loads(json_str)
        except json.JSONDecodeError:
            return cls(version=1, tracks=[], playlists={}, settings={}, podcast_subscriptions=[], podcast_episode_cache={})
        return cls.from_dict(data)
    
    def _lookup(self, attribute: str, value: str) -> Optional[Track]:
        """Find one track by `id` or `file_hash`, through a lazy index.

        Every request for a stream resolves the track first, and a Range request
        is not one request — seeking through a track is a burst of them. On a
        library of any size the linear scan this replaces was the most-executed
        loop in the engine.

        The index is rebuilt whenever the list it was built from changed length,
        and a hit is verified before it is returned, so a track edited in place
        can never be answered with a stale object.
        """
        index = getattr(self, "_indexes", None)
        if index is not None and getattr(self, "_indexed_count", -1) == len(self.tracks):
            found = index[attribute].get(value)
            # A track whose identity was edited in place would still be indexed
            # under the old one. Cheap to check, and it turns a wrong answer
            # into a rebuild.
            if found is None or getattr(found, attribute, None) == value or (attribute == "id" and found.item_id == value):
                return found

        by_id: Dict[str, Track] = {}
        by_hash: Dict[str, Track] = {}
        for track in self.tracks:
            by_id.setdefault(track.id, track)
            if track.item_id:
                by_id.setdefault(track.item_id, track)
            if track.file_hash:
                by_hash.setdefault(track.file_hash, track)
        self._indexes = {"id": by_id, "file_hash": by_hash}
        self._indexed_count = len(self.tracks)
        return self._indexes[attribute].get(value)

    def get_track_by_id(self, track_id: str) -> Optional[Track]:
        """Find track by ID."""
        return self._lookup("id", track_id)

    def get_track_by_hash(self, file_hash: str) -> Optional[Track]:
        """Find track by file hash."""
        return self._lookup("file_hash", file_hash)

    def remap_track_ids(self, replacements: Optional[Dict[str, str]], *, references: bool = True) -> bool:
        """Move every durable reference when a technical track id changes.

        Managed tracks historically used the content hash as their public id.
        Remuxing or otherwise repairing the same audio therefore gives it a new
        id.  A replacement is not complete until the track row, playlist
        entries, and an explicitly selected playlist cover all move together.

        Mappings may contain old aliases (``old -> middle -> current``); resolve
        the complete chain so a stale client or export cannot resurrect an
        intermediate id.  Playlist duplicates are intentional and retain their
        order.
        """
        if not replacements:
            return False

        aliases = {
            str(old): str(new)
            for old, new in replacements.items()
            if old and new and str(old) != str(new)
        }
        if not aliases:
            return False

        def current_id(track_id: str) -> str:
            value = str(track_id)
            seen = set()
            while value in aliases and value not in seen:
                seen.add(value)
                value = aliases[value]
            # A cycle is invalid input; leaving the original reference alone is
            # safer than choosing an arbitrary member of it.
            return str(track_id) if value in seen else value

        changed = False
        for track in self.tracks:
            old_id = track.id
            new_id = current_id(old_id)
            if new_id != old_id:
                track.id = new_id
                changed = True
            old_hash = track.file_hash
            new_hash = current_id(old_hash) if old_hash else old_hash
            if new_hash != old_hash:
                track.file_hash = new_hash
                changed = True
        if changed:
            self._indexes = None

        if not references:
            return changed
        playlist_map = self.playlists if isinstance(self.playlists, dict) else {}
        for name, track_ids in list(playlist_map.items()):
            if not isinstance(track_ids, list):
                continue
            stable = {track.item_id for track in self.tracks if track.item_id}
            remapped = [track_id if track_id in stable else current_id(track_id) for track_id in track_ids]
            if remapped != track_ids:
                playlist_map[name] = remapped
                changed = True

        settings = self.settings if isinstance(self.settings, dict) else {}
        covers = settings.get("playlist_covers")
        if isinstance(covers, dict):
            for name, track_id in list(covers.items()):
                if not isinstance(track_id, str):
                    continue
                remapped = track_id if any(track.item_id == track_id for track in self.tracks) else current_id(track_id)
                if remapped != track_id:
                    covers[name] = remapped
                    changed = True

        return changed

    def add_track(self, track: Track) -> None:
        """Add a track to the library, dating it if the caller has not.

        An account's library is dated before it gets here: every acquisition
        into one goes through :meth:`shared.collection.library_dates.Holdings.claim`, which
        knows whether the account already held the song (a download of a song
        saved weeks ago keeps that day). What still arrives undated — the shared
        pool's own catalog — joined just now.
        """
        if not track.added_at:
            track.added_at = utc_now_iso_naive()
        self.tracks.append(track)
        self._indexes = None
        self.last_updated = utc_now_iso_naive()

    def remove_track(self, track_id: str) -> bool:
        """
        Remove track from library.
        
        Returns:
            True if track was removed, False if not found
        """
        for i, track in enumerate(self.tracks):
            if track.id == track_id:
                self.tracks.pop(i)
                self._indexes = None
                self.last_updated = utc_now_iso_naive()
                return True
        return False
    
    def copy_for_playlist_edit(self) -> 'LibraryMetadata':
        """Detach playlist state until the edited library commits."""
        return replace(self, playlists=deepcopy(self.playlists), settings=deepcopy(self.settings))

    def create_playlist(self, name: str, track_ids: Optional[List[str]] = None) -> None:
        """Create a new playlist."""
        self.playlists[name] = track_ids or []
        if isinstance(self.settings.get("playlist_order"), list):
            self.settings["playlist_order"] = self.ordered_playlist_names()
        self.assign_playlist_ids()
        self.last_updated = utc_now_iso_naive()

    def assign_playlist_ids(self) -> bool:
        """Hold the invariant: every playlist has one stable id (`PLAYLIST_IDS`)."""
        return assign_playlist_ids(list(self.playlists), self.settings)

    def playlist_id(self, name: str) -> Optional[str]:
        """The stable id of playlist ``name``, or None if it has none yet."""
        ids = self.settings.get(PLAYLIST_IDS)
        value = ids.get(name) if isinstance(ids, dict) and name in self.playlists else None
        return value if isinstance(value, str) else None

    def playlist_named_by(self, playlist_id: str) -> Optional[str]:
        """The current name of the playlist whose stable id is ``playlist_id``."""
        ids = self.settings.get(PLAYLIST_IDS)
        if isinstance(ids, dict):
            for name, value in ids.items():
                if value == playlist_id and name in self.playlists:
                    return name
        return None
    
    def add_to_playlist(self, playlist_name: str, track_id: str) -> bool:
        """
        Add track to playlist.
        
        Returns:
            True if successful, False if playlist doesn't exist
        """
        if playlist_name not in self.playlists:
            return False
        if track_id not in self.playlists[playlist_name]:
            self.playlists[playlist_name].append(track_id)
            self.last_updated = utc_now_iso_naive()
        return True

    def remove_from_playlist(self, playlist_name: str, track_id: str) -> bool:
        """
        Remove track from playlist.
        
        Returns:
            True if removed or playlist didn't contain track, False if playlist doesn't exist
        """
        if playlist_name not in self.playlists:
            return False
        ids = self.playlists[playlist_name]
        if track_id in ids:
            ids.remove(track_id)
            stored_cover = self.get_playlist_cover_track_id(playlist_name)
            if stored_cover == track_id:
                pc = self.settings.get("playlist_covers")
                if isinstance(pc, dict):
                    pc.pop(playlist_name, None)
            self.last_updated = utc_now_iso_naive()
        return True

    def delete_playlist(self, name: str) -> bool:
        """
        Delete a playlist by name.
        
        Returns:
            True if deleted, False if not found
        """
        if name not in self.playlists:
            return False
        del self.playlists[name]
        if isinstance(self.settings.get("playlist_order"), list):
            self.settings["playlist_order"] = self.ordered_playlist_names()
        for key in ("playlist_covers", PLAYLIST_IDS):
            mapping = self.settings.get(key)
            if isinstance(mapping, dict):
                mapping.pop(name, None)
        self.last_updated = utc_now_iso_naive()
        return True

    def rename_playlist(self, old_name: str, new_name: str) -> bool:
        """
        Rename a playlist.
        
        Returns:
            True if renamed, False if old name not found or new name already exists
        """
        if old_name not in self.playlists or new_name in self.playlists:
            return False
        order = self.ordered_playlist_names()
        self.playlists[new_name] = self.playlists.pop(old_name)
        if isinstance(self.settings.get("playlist_order"), list):
            self.settings["playlist_order"] = [new_name if name == old_name else name for name in order]
        for key in ("playlist_covers", PLAYLIST_IDS):
            mapping = self.settings.get(key)
            if isinstance(mapping, dict) and old_name in mapping:
                mapping[new_name] = mapping.pop(old_name)
        self.last_updated = utc_now_iso_naive()
        return True

    def get_playlist_cover_track_id(self, playlist_name: str) -> Optional[str]:
        """Track id whose art is used as playlist cover, or None for default (first track)."""
        m = self.settings.get("playlist_covers")
        if not isinstance(m, dict):
            return None
        v = m.get(playlist_name)
        if isinstance(v, str) and v:
            return v
        return None

    def set_playlist_cover_track_id(self, playlist_name: str, track_id: Optional[str]) -> bool:
        """
        Set or clear custom playlist cover (must reference a track currently in the playlist).
        Passing None or empty string clears the preference.
        """
        if playlist_name not in self.playlists:
            return False
        if not track_id:
            pc = self.settings.get("playlist_covers")
            if isinstance(pc, dict):
                pc.pop(playlist_name, None)
            self.last_updated = utc_now_iso_naive()
            return True
        if track_id not in self.playlists[playlist_name]:
            return False
        pc_raw = self.settings.setdefault("playlist_covers", {})
        if not isinstance(pc_raw, dict):
            pc_raw = {}
            self.settings["playlist_covers"] = pc_raw
        pc_raw[playlist_name] = track_id
        self.last_updated = utc_now_iso_naive()
        return True

    def set_playlist_tracks(self, name: str, track_ids: List[str]) -> bool:
        """
        Set the ordered list of track IDs for a playlist (used for reorder).
        
        Returns:
            True if set, False if playlist doesn't exist
        """
        if name not in self.playlists:
            return False
        self.playlists[name] = list(track_ids)
        cv = self.get_playlist_cover_track_id(name)
        if cv and cv not in self.playlists[name]:
            pc = self.settings.get("playlist_covers")
            if isinstance(pc, dict):
                pc.pop(name, None)
        self.last_updated = utc_now_iso_naive()
        return True

    def ordered_playlist_names(self) -> List[str]:
        return ordered_playlist_names(self.playlists, self.settings)

    def reorder_playlists(self, ordered_names: List[str]) -> None:
        """Rebuild playlists dict in the given order (preserves only listed names)."""
        new_playlists = {}
        for name in ordered_names:
            if name in self.playlists:
                new_playlists[name] = self.playlists[name]
        self.playlists = new_playlists
        self.settings["playlist_order"] = list(new_playlists)
        pc = self.settings.get("playlist_covers")
        if isinstance(pc, dict):
            valid = set(self.playlists.keys())
            for k in list(pc.keys()):
                if k not in valid:
                    del pc[k]
        self.assign_playlist_ids()
        self.last_updated = utc_now_iso_naive()


def ordered_playlist_names(playlists: Dict[str, List[str]], settings: Dict[str, Any]) -> List[str]:
    """Explicit order survives JSON serializers that sort mapping keys."""
    stored = settings.get("playlist_order")
    result = []
    for name in stored if isinstance(stored, list) else []:
        if isinstance(name, str) and name in playlists and name not in result:
            result.append(name)
    return result + sorted(name for name in playlists if name not in result)


def merge_playlist_maps(
    a: Optional[Dict[str, List[str]]],
    b: Optional[Dict[str, List[str]]],
) -> Dict[str, List[str]]:
    """
    Merge two playlist maps (name -> track ids). Union of playlist names;
    for names present in both, concatenate unique ids in order (a first, then b-only).
    """
    if not a:
        a = {}
    if not b:
        b = {}
    out: Dict[str, List[str]] = {}
    for name in set(a.keys()) | set(b.keys()):
        la = a.get(name)
        lb = b.get(name)
        if la is None:
            out[name] = list(lb)
        elif lb is None:
            out[name] = list(la)
        else:
            seen = set(la)
            merged = list(la)
            for tid in lb:
                if tid not in seen:
                    merged.append(tid)
                    seen.add(tid)
            out[name] = merged
    return out


@dataclass
class PlayerConfig:
    """
    Player configuration stored locally on each device.
    
    Contains credentials for accessing cloud storage and local preferences.
    """
    provider: StorageProvider
    endpoint: str
    bucket: str
    access_key_id: str
    secret_access_key: str
    region: Optional[str] = None
    public: bool = False
    cache_max_size_gb: int = 50
    cache_location: str = "~/.cache/musicplayer/"
    last_sync: Optional[str] = None
    quality_preference: str = "high"  # Note: Standard, high, ultra
    watch_folders: List[str] = field(default_factory=list)
    is_encrypted: bool = False
    
    def to_dict(self, encrypt: bool = True) -> Dict[str, Any]:
        """Convert config to dictionary, optionally encrypting credentials."""
        from shared.identity.crypto import CredentialManager
        
        data = asdict(self)
        data['provider'] = self.provider.value
        
        if encrypt and not self.is_encrypted:
            data['access_key_id'] = CredentialManager.encrypt(self.access_key_id)
            data['secret_access_key'] = CredentialManager.encrypt(self.secret_access_key)
            data['is_encrypted'] = True
            
        return data
    
    @classmethod
    def from_dict(cls, data: Dict[str, Any]) -> 'PlayerConfig':
        """Create PlayerConfig from dictionary, decrypting if necessary."""
        from shared.identity.crypto import CredentialManager
        
        # Note: Filter out keys that are not in the dataclass
        import dataclasses
        field_names = {f.name for f in dataclasses.fields(cls)}
        filtered_data = {k: v for k, v in data.items() if k in field_names}
        
        filtered_data['provider'] = StorageProvider(filtered_data['provider'])
        
        if filtered_data.get('is_encrypted', False):
            # Note: Decrypt for in-memory use
            dec_id = CredentialManager.decrypt(filtered_data['access_key_id'])
            dec_key = CredentialManager.decrypt(filtered_data['secret_access_key'])
            
            # Note: If decryption works, update data. if not (e.g. wrong machine),
            # Note: We keep encrypted strings (which will fail auth, but not crash)
            if dec_id is not None and dec_key is not None:
                filtered_data['access_key_id'] = dec_id
                filtered_data['secret_access_key'] = dec_key
                filtered_data['is_encrypted'] = False # Note: Marked as raw in memory
        
        return cls(**filtered_data)
    
    def to_json(self, indent: int = 2) -> str:
        """Serialize to JSON."""
        return json.dumps(self.to_dict(), indent=indent)
    
    @classmethod
    def from_json(cls, json_str: str) -> 'PlayerConfig':
        """Deserialize from JSON."""
        return cls.from_dict(json.loads(json_str))
