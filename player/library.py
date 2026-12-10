"""
Core library management for the player.
Handles canonical SQLite state, portable exports, URLs, and playlists.
"""

import json
import logging
import os
import threading
import time
from pathlib import Path
from typing import Callable, Dict, List, Optional
from contextlib import nullcontext
from copy import deepcopy
from dataclasses import replace
from shared.collection.library_lifecycle import after_release, coordinated, serialized, retire, drain
from shared.atomic_file import copy_of, publish, text_pieces
from shared.collection.models import (
    LibraryMetadata,
    Track,
    PlayerConfig,
    StorageProvider,
    merge_playlist_maps,
    merge_podcast_subscriptions,
)
from shared.constants import LIBRARY_METADATA_FILENAME
from shared.path_resolver import resolve_local_track_path, track_storage_key
from shared.app_config import get_output_dir
from shared.runtime import get_config_dir
from setup_tool.provider_factory import StorageProviderFactory

logger = logging.getLogger(__name__)


def _output_dir_for_library() -> Optional[Path]:
    """Return OUTPUT_DIR so player and API both see the path. Checks config dir first (same place we save from webapp)."""
    out = get_output_dir()
    if out:
        return out
    try:
        out = os.environ.get("OUTPUT_DIR")
        if out:
            return Path(out).expanduser().resolve()
    except Exception:
        pass
    # Note: Canonical path set from webapp settings same file for all processes regardless of cwd
    try:
        config_dir = get_config_dir()
        out_file = config_dir / "output_dir"
        if out_file.exists():
            raw = out_file.read_text().strip()
            if raw:
                return Path(raw).expanduser().resolve()
    except Exception:
        pass
    return None


def _music_dir_manifest_is_shared() -> bool:
    """Whether OUTPUT_DIR/library.json belongs to the instance rather than to me.

    Lazy import: this module is also loaded by CLI paths that never touch the
    account tables.
    """
    try:
        from shared.identity.users import instance_has_multiple_users

        return instance_has_multiple_users()
    except Exception:
        return False
from shared.database import USER_DB_FILENAME, DatabaseManager, StaleLibraryWrite
from shared.identity.user_context import user_config_dir
import shutil


class LibraryManager:
    """Manages one person's music library and stream URLs.

    The audio files themselves are shared: they live in a content-addressed
    pool under the instance's output directory, so two people who own the same
    track point at the same file. What is private is this library — which
    tracks are in *your* library, and the metadata you edited on them.
    """

    def __init__(self, silent: bool = False):
        self.silent = silent
        self.metadata: Optional[LibraryMetadata] = None
        self.config: Optional[PlayerConfig] = None
        self.provider = None
        # Resolved once at construction. A manager belongs to one person, so
        # its paths must not follow whichever user is bound when a background
        # save fires.
        self.user_config_dir = user_config_dir()
        self.manifest_path = self.user_config_dir / LIBRARY_METADATA_FILENAME
        self.db = DatabaseManager(str(self.user_config_dir / USER_DB_FILENAME))
        # Before anything reads or writes this library. A track that predates
        # `added_at` is dated from its own audio file here; let one save run
        # first and every one of those rows would be stamped with the instant of
        # that save instead, and the library would read as if it had been
        # acquired in a single afternoon.
        try:
            self.db.backfill_added_at()
        except Exception as exc:  # never block a library on a dating pass
            self._log(f"Could not date pre-existing tracks: {exc}")
        self._library_revision = self.db.get_library_revision()
        self._lock = threading.Lock()
        # Exports copy the first file they publish into the others; two exports
        # of this library must not interleave (Windows cannot replace a file
        # another export is still reading).
        self._export_lock = threading.Lock()
        # Paths whose write failed once (e.g. read-only music mount). Logged once,
        # then skipped, so a read-only output dir doesn't spam every save.
        self._unwritable_paths: set[str] = set()
        
        # Media cache is opened only by playback/update paths. Library reads do
        # not need a third SQLite connection merely to construct this manager.
        self._cache = None
        self._cache_unavailable = False
        
        self._load_config()
        if self.config:
            self._init_network()

    @property
    def cache(self):
        if self._cache is None and not self._cache_unavailable:
            try:
                from .cache import CacheManager

                self._cache = CacheManager()
            except ImportError:
                self._cache_unavailable = True
        return self._cache

    def _log(self, msg: str):
        if not self.silent:
            print(msg)

    def _load_config(self):
        """Load player configuration and ensure it's encrypted on disk."""
        try:
            config_path = get_config_dir() / "config.json"
            if config_path.exists():
                with open(config_path, 'r') as f:
                    data = json.load(f)
                    
                self.config = PlayerConfig.from_dict(data)
                
                # Note: Migration if it was plain text on disk, save it back encrypted
                if not data.get('is_encrypted', False):
                    self._log("Migrating config to encrypted format...")
                    with open(config_path, 'w') as f:
                        f.write(self.config.to_json())
        except Exception as e:
            self._log(f"Error loading config: {e}")
            
    def _init_network(self):
        """Initialize storage provider."""
        if self.config:
            # Note: Reconstruct credentials from config
            creds = {
                'access_key_id': self.config.access_key_id,
                'secret_access_key': self.config.secret_access_key,
                'region': self.config.region,
                'endpoint': self.config.endpoint,
                'application_key_id': self.config.access_key_id,
                'application_key': self.config.secret_access_key
            }
            
            # Note: Provider-specific credential adjustments
            if self.config.provider == StorageProvider.CLOUDFLARE_R2 and self.config.endpoint:
                try:
                    creds['account_id'] = self.config.endpoint.split('//')[1].split('.')[0]
                except Exception:
                    pass
            elif self.config.provider == StorageProvider.LOCAL:
                creds = {'base_path': self.config.endpoint}
            elif self.config.provider == StorageProvider.BACKBLAZE_B2:
                # Note: B2 uses application_key_id/application_key
                creds = {
                    'application_key_id': self.config.access_key_id,
                    'application_key': self.config.secret_access_key,
                }
                
            self.provider = StorageProviderFactory.create(self.config.provider)
            try:
                self.provider.authenticate(creds)
            except (PermissionError, FileNotFoundError, ValueError) as e:
                self._log(
                    f"Storage path unavailable: {e}. "
                    "Edit ~/.config/soundsible/config.json (endpoint / base_path) or use Settings → Storage to set a writable folder."
                )
                raise
            
            # Note: Ensure we know the bucket name
            self.provider.bucket_name = self.config.bucket
            if hasattr(self.provider, 'bucket') and self.provider.bucket is None:
                # Note: For B2 specific setup if needed
                try:
                    self.provider.bucket = self.provider.api.get_bucket_by_name(self.config.bucket)
                except Exception:
                    pass

    @staticmethod
    def _atomic_write(path: Path, fill: Callable) -> None:
        """One published export copy; the seam tests use to make a copy fail."""
        publish(path, fill)

    def _export_metadata(self, metadata: Optional[LibraryMetadata] = None, *, hold=None) -> None:
        """Best-effort portable exports after SQLite has committed.

        The library is serialized once, in pieces, into the first writable
        destination; the other copies and the storage provider's are byte
        copies of that file. Memory stays bounded by one block of tracks rather
        than the whole document, and every copy has the same content.

        Without ``metadata`` the live library is exported, read under ``hold``
        so no writer changes it mid-serialization. The provider upload copies
        the finished file and runs outside ``hold``: a slow remote must not
        stall this account's writers while they wait on it.
        """
        destinations = [self.manifest_path]
        shared_pool = _music_dir_manifest_is_shared()
        out_dir = None if shared_pool else _output_dir_for_library()
        if out_dir:
            destinations.append(Path(out_dir).expanduser().resolve() / LIBRARY_METADATA_FILENAME)

        with self._export_lock:
            started = time.perf_counter()
            source: Optional[Path] = None
            # Published metadata snapshots are never mutated in place by writers,
            # so hold the lock only long enough to capture the current reference.
            if metadata is None:
                with hold or nullcontext():
                    metadata = self.metadata
            if metadata is None:
                return
            for path in destinations:
                key = str(path)
                try:
                    if source is None:
                        self._atomic_write(path, text_pieces(metadata.iter_json()))
                        source = path
                    else:
                        self._atomic_write(path, copy_of(source))
                    self._unwritable_paths.discard(key)
                except OSError as exc:
                    if key not in self._unwritable_paths:
                        self._log(f"Library export not writable, skipping {path}: {exc}")
                    self._unwritable_paths.add(key)
            if self.provider and source is None and not shared_pool:
                # Nothing local to copy from, so the provider serializes the
                # live library itself. Only reachable when the config dir is
                # unwritable, where the SQLite commit would not have landed.
                try:
                    self.provider.save_library(metadata)
                except Exception as exc:
                    self._log(f"Remote library export failed: {exc}")

            if self.provider:
                try:
                    if shared_pool:
                        key = f"users/{self.user_config_dir.name}/library.json"
                        if source is not None:
                            self.provider.save_library_file(source, remote_key=key)
                        else:
                            self._log("Personal export unavailable; shared pool catalog left intact")
                    elif source is not None:
                        self.provider.save_library_file(source)
                except Exception as exc:
                    self._log(f"Remote library export failed: {exc}")

            if source is not None:
                # Evidence for whether exports are worth coalescing on this instance.
                try:
                    size = source.stat().st_size
                except OSError:
                    size = -1
                logger.info("Exported library.json: %d bytes, %d local copies%s, %.1f ms",
                            size, sum(str(path) not in self._unwritable_paths for path in destinations),
                            " + storage provider" if self.provider else "",
                            (time.perf_counter() - started) * 1000)

    @serialized
    def _save_metadata(
        self,
        *,
        metadata=None,
        id_replacements: Optional[Dict[str, str]] = None,
        operation_id=None,
        playlist_entry=None,
        collection_membership=None,
        acquisition_keys=(),
        expected_revision: Optional[int] = None,
    ) -> bool:
        """
        Commit the canonical SQLite snapshot, then refresh portable exports.

        The write is pinned to the revision this manager last saw. A snapshot
        that predates somebody else's commit is refused rather than written:
        this saves the *whole* library, so committing it would silently undo
        their change — a renamed playlist reverting to its old name, a song
        someone else added dropping out of the list. On refusal the canonical
        state is reloaded (so the next attempt builds on it) and the caller is
        told the change did not land, which is the honest answer.
        """
        candidate = metadata if metadata is not None else self.metadata
        if candidate is None:
            return False

        with self._lock:
            self.last_save_error = None
            try:
                self._library_revision = self.db.replace_library(
                    candidate,
                    id_replacements=id_replacements,
                    expected_revision=self._library_revision if expected_revision is None else expected_revision,
                    **({"operation_id": operation_id} if operation_id else {}),
                    **({"playlist_entry": playlist_entry} if playlist_entry is not None else {}),
                    **({"collection_membership": collection_membership} if collection_membership is not None else {}),
                    **({"acquisition_keys": acquisition_keys} if acquisition_keys else {}),
                )
                # Acquisitions stage a detached model. Publish it only after
                # its sources and item identities have committed together.
                self.metadata = candidate
                # replace_library is also the alias-normalization boundary, so
                # serialize only after it has moved every durable reference.
                # Exports can reach remote storage: run them once every
                # account's lifecycle lock is released, not while holding it.
                after_release(self._export_committed, key=('library-export', id(self)))
                return True
            except StaleLibraryWrite as e:
                self._log(f"Library changed underneath this save, not writing: {e}")
                # Adopt what is actually there. Without this the manager keeps
                # a revision nothing matches and every later save fails too.
                self.last_save_error = "library_conflict"
                self._reload_canonical()
                return False
            except Exception as e:
                self.last_save_error = "library_storage_unavailable"
                self._log(f"Error saving metadata: {e}")
                self._reload_canonical()
                return False

    @serialized
    def patch_track_metadata(self, track_id: str, changes: dict) -> bool:
        """Apply only declared fields; publish a detached snapshot after durable commit."""
        from shared.collection.library_fingerprint import fingerprint
        from shared.collection.library_lifecycle import LibraryPersistenceError
        allowed = {'title', 'artist', 'album', 'album_artist', 'cover_source', 'metadata_modified_by_user'}
        if not changes or not set(changes) <= allowed:
            raise ValueError('Unsupported track metadata edit')
        self.refresh_if_stale()
        with self._lock:
            live = self.metadata
            if live is None:
                return False
            metadata = live
            self.last_save_error = None
            try:
                source = self.db.public_source()
                committed = source['fingerprint'] if source else None
                before = fingerprint(live) if source else None
                use_stored = source is None or before != committed
                if use_stored:
                    if source is not None:
                        # The loaded view can carry derived catalog credits; read raw
                        # rows and verify the live projected model in one SQLite pass.
                        metadata, revision, projected_fp = self.db.load_stored_and_projected_fingerprint()
                        if metadata is None or projected_fp != before:
                            raise ValueError('Track edit requires an unchanged canonical library')
                    else:
                        metadata, revision = self.db.load_library_snapshot(project_artists=False)
                    if revision != self._library_revision:
                        raise StaleLibraryWrite(self._library_revision, revision)
                    before = fingerprint(metadata) if metadata is not None else None
                track = metadata.get_track_by_id(track_id) if metadata else None
                if track is None:
                    return False
                updated = replace(track, **changes)
                candidate = replace(metadata, tracks=[updated if item.id == track_id else item
                                                      for item in metadata.tracks])
                if source is None or before != committed:
                    revision = self.db.replace_library(candidate, expected_revision=self._library_revision)
                else:
                    revision = self.db.patch_track_metadata(
                        track_id, changes, expected_revision=self._library_revision,
                        previous_fingerprint=before, metadata=candidate)
                if source is None or (use_stored and bool({'artist', 'album', 'album_artist'} & changes.keys())):
                    self._reload_canonical()
                elif use_stored:
                    live_track = live.get_track_by_id(track_id)
                    if live_track is None:
                        self._reload_canonical()
                    else:
                        published = replace(live_track, **changes)
                        self.metadata = replace(live, tracks=[
                            published if item.id == track_id else item for item in live.tracks
                        ])
                        self._library_revision = revision
                else:
                    self.metadata = candidate
                    self._library_revision = revision
            except Exception as exc:
                self.last_save_error = 'library_conflict' if isinstance(exc, StaleLibraryWrite) else 'library_storage_unavailable'
                self._reload_canonical()
                raise LibraryPersistenceError(self.last_save_error) from exc
            after_release(self._export_committed, key=('library-export', id(self)))
            return True

    def _export_committed(self) -> None:
        try:
            self._export_metadata(hold=self._lock)
        except Exception as exc:
            self._log(f"Library committed; portable export failed: {exc}")

    def require_saved(self, **kwargs):
        if not self._save_metadata(**kwargs):
            from shared.collection.library_lifecycle import LibraryPersistenceError
            raise LibraryPersistenceError(getattr(self, 'last_save_error', None))

    def _publish_snapshot(self, metadata: LibraryMetadata, revision: int, *, allow_equal: bool = False) -> bool:
        """Atomically install a committed snapshot if it does not move backwards."""
        with coordinated(), self._lock:
            if (revision > self._library_revision
                    or ((allow_equal or self.metadata is None) and revision >= self._library_revision)):
                self.metadata = metadata
                self._library_revision = revision
                return True
        return False

    def _reload_canonical(self):
        try:
            self.metadata, self._library_revision = self.db.load_library_snapshot()
        except Exception:
            # Do not keep an uncommitted snapshot that a later save could leak.
            self.metadata = None

    def sync_library(self, silent: bool = None) -> bool:
        """
        Perform a Universal Sync:
        1. Download remote library.json
        2. Merge with any local deep-scanned tracks
        3. Save unified manifest to cloud and local cache
        """
        # Note: Allow override or use class default
        is_silent = silent if silent is not None else self.silent
        def _log_local(msg):
            if not is_silent: print(msg)

        cache_path = self.manifest_path

        # Once migrated, SQLite is authoritative. Sync reloads that snapshot and
        # regenerates portable exports; stale or hand-edited JSON cannot mutate it.
        canonical, revision = self.db.load_library_snapshot()
        if canonical is not None:
            with coordinated():
                self._publish_snapshot(canonical, revision, allow_equal=True)
                after_release(self._export_committed, key=('library-export', id(self)))
            return True

        # A per-user manifest is the authoritative legacy source: it names this
        # account's tracks and nobody else's. The portable OUTPUT_DIR copy may be
        # shared between accounts, left behind by another machine, or written by
        # a process that is not this library at all — including a test run.
        #
        # Authoritative, but only while it has something to say. An empty or
        # stale manifest adopted here becomes the canonical library, and the
        # export below then writes that emptiness over the portable copy — the
        # loss this ordering exists to prevent, in the other direction. When it
        # cannot answer, the portable manifest gets its turn.
        if self._load_from_cache(cache_path) and self.metadata and self.metadata.tracks:
            if self._is_cache_likely_stale():
                _log_local("Per-user library manifest does not match the current music path.")
            else:
                _log_local(f"Loaded per-user library manifest: {len(self.metadata.tracks)} tracks.")
                self._backup_legacy_manifest(cache_path)
                return self._save_metadata()

        # A portable manifest bootstraps an account whose own manifest is
        # missing, empty or from somewhere else. It never overwrites one that
        # still describes this music path.
        out_dir = None if _music_dir_manifest_is_shared() else _output_dir_for_library()
        if out_dir:
            path_at_music = Path(out_dir).expanduser().resolve() / LIBRARY_METADATA_FILENAME
            if path_at_music.exists():
                try:
                    json_str = path_at_music.read_text()
                    lib = LibraryMetadata.from_json(json_str)
                    if lib.tracks:
                        _log_local(f"Loaded library from music path ({path_at_music.parent}): {len(lib.tracks)} tracks.")
                        # The download pool's library.json may have no playlists; the config cache can be newer.
                        if cache_path.exists():
                            try:
                                cached = LibraryMetadata.from_json(cache_path.read_text())
                                lib.playlists = merge_playlist_maps(lib.playlists, cached.playlists)
                            except Exception as e:
                                _log_local(f"Warning: Could not merge playlists from cache: {e}")
                        self._backup_legacy_manifest(cache_path)
                        self.metadata = lib
                        self._save_metadata()
                        return True
                except Exception as e:
                    _log_local(f"Could not load library from music path: {e}")

        if not self.provider:
            _log_local("No storage provider configured. Using local cache only.")
            ok = self._load_from_cache(cache_path)
            if ok:
                self._backup_legacy_manifest(cache_path)
                if self.metadata and self._is_cache_likely_stale():
                    _log_local("Cached library does not match current music path; starting fresh.")
                    self.metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
                return self._save_metadata()
            self.metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
            return self._save_metadata()

        try:
            _log_local("Syncing library (Universal 3-way merge)...")
            
            # Note: 1. Get remote
            remote_json = self.provider.download_json(LIBRARY_METADATA_FILENAME)
            remote_lib = None
            if remote_json:
                remote_lib = LibraryMetadata.from_json(remote_json)
            
            # Note: 2. Get local (from cache/previous sync)
            local_lib = None
            if cache_path.exists():
                local_content = cache_path.read_text().strip()
                if local_content:
                    try:
                        local_lib = LibraryMetadata.from_json(local_content)
                    except Exception as e:
                        _log_local(f"Warning: Cached library corrupted: {e}")
            
            # Note: 3. Merge logic
            if not remote_lib and not local_lib:
                _log_local("Initializing fresh library metadata...")
                self.metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
                # Note: Save immediately to initialize the remote/local files
                self._save_metadata()
                return True

            # Note: Don't use config-dir cache when the configured source has no library (e.g. new system,
            # Note: Same path as previous install but no library.JSON there). otherwise we show stale
            # Note: Tracks from another machine that can't be played.
            if not remote_lib and local_lib and self.config and self.config.provider == StorageProvider.LOCAL:
                _log_local("Configured music path has no library.json; ignoring stale cache and starting fresh.")
                self.metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
                self._save_metadata()
                return True

            # Note: If we would use cache but cached tracks don't exist at current output_dir, start fresh
            # Note: (E.g. new clone, same user, cache from 2 weeks ago, music path set to different drive)
            if not remote_lib and local_lib and self._is_cache_likely_stale(local_lib):
                _log_local("Cached library does not match current music path; starting fresh.")
                self.metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
                self._save_metadata()
                return True

            if not remote_lib:
                self.metadata = local_lib
            elif not local_lib:
                self.metadata = remote_lib
            else:
                # Note: Merge combine tracks by ID, keeping newest metadata
                # Note: We prioritize remote version but preserve local_path for this machine
                
                # Note: START WITH remote - this is the source of truth for library content
                track_map = {t.id: t for t in remote_lib.tracks}
                
                # Note: Now layer on local metadata (specifically paths)
                for lt in local_lib.tracks:
                    if lt.id in track_map:
                        rt = track_map[lt.id]
                        # Note: User-edited metadata in library.json must win over stale remote titles
                        if getattr(lt, "metadata_modified_by_user", False):
                            rt.title = lt.title
                            rt.artist = lt.artist
                            rt.album = lt.album
                            rt.album_artist = lt.album_artist
                            rt.metadata_modified_by_user = True
                            if lt.cover_source is not None:
                                rt.cover_source = lt.cover_source
                        # Note: If we have a local path for a known track, use it (if valid)
                        if lt.local_path and os.path.exists(lt.local_path):
                            rt.local_path = lt.local_path
                            rt.is_local = True
                    else:
                        # Note: This track is ONLY in local.
                        # Note: It's likely A new local scan that hasn't been uploaded yet.
                        if lt.local_path and os.path.exists(lt.local_path):
                            track_map[lt.id] = lt
                
                remote_lib.tracks = list(track_map.values())
                remote_lib.version = max(remote_lib.version, local_lib.version) + 1
                # Note: Track merge used remote as base; playlists/settings must merge too or local edits vanish.
                remote_lib.playlists = merge_playlist_maps(remote_lib.playlists, local_lib.playlists)
                remote_lib.settings = {**local_lib.settings, **remote_lib.settings}
                remote_lib.podcast_subscriptions = merge_podcast_subscriptions(
                    remote_lib.podcast_subscriptions, local_lib.podcast_subscriptions
                )
                remote_lib.podcast_episode_cache = {
                    **(local_lib.podcast_episode_cache or {}),
                    **(remote_lib.podcast_episode_cache or {}),
                }
                self.metadata = remote_lib

            # Note: 4. Save back using unified method
            self._backup_legacy_manifest(cache_path)
            success = self._save_metadata()
            if success:
                _log_local(f"✓ Sync complete: {len(self.metadata.tracks)} tracks unified.")
            return success

        except Exception as e:
            if not is_silent:
                self._log(f"Sync failed: {e}")
                import traceback
                traceback.print_exc()
            if self._load_from_cache(cache_path):
                self._backup_legacy_manifest(cache_path)
                return self._save_metadata()
            return False

    def _backup_legacy_manifest(self, cache_path: Path) -> None:
        """Keep exactly one pre-SQLite recovery copy during migration."""
        backup = cache_path.with_name(f"{cache_path.name}.pre-sqlite.bak")
        if cache_path.exists() and not backup.exists():
            try:
                shutil.copy2(cache_path, backup)
            except OSError as exc:
                self._log(f"Could not back up legacy library manifest: {exc}")

    def get_track_url(self, track: Track) -> Optional[str]:
        """
        Get a playable URL for a track.
        Resolution Order:
        1. Current OUTPUT_DIR (resolve at read via path_resolver)
        2. Cache path (if exists)
        3. Cloud URL (signed/presigned)
        """
        # Note: 1. Resolve from current output_dir (no stored path)
        resolved = resolve_local_track_path(track)
        if resolved:
            return resolved

        # Note: 2. Cache
        if self.cache:
            cached_path = self.cache.get_cached_path(track.id)
            if cached_path and os.path.exists(cached_path):
                return cached_path
                
        # Note: 3. Cloud provider
        if self.provider:
            remote_key = track_storage_key(track)
            return self.provider.get_file_url(remote_key)
            
        return None

    def get_cover_url(self, track: Track) -> Optional[str]:
        """
        Get a local path or URL for cover art using the CoverFetchManager.
        """
        from player.cover_manager import CoverFetchManager
        manager = CoverFetchManager.get_instance()
        
        from shared.media.artwork import artwork_store
        store = artwork_store()
        ref = store.effective_ref(track.id)
        if getattr(track, "cover_source", None) == "none" or (ref and ref["source"] == "none"):
            return None
        original = store.effective_path(track.id)
        if original:
            return original

        # Note: 1. Check if already cached for THIS track
        path = manager.get_cached_path(track.id)
        if path and os.path.exists(path):
            return path

        # Note: 2. Trigger async fetch if not found at all
        # Note: Pass the local track path if available for embedded extraction
        embedded_path = self.get_track_url(track)
        if embedded_path and not embedded_path.startswith('http'):
            manager.request_cover(track, embedded_cache_info=embedded_path)
        else:
            manager.request_cover(track)
            
        return None

    def refresh_if_stale(self):
        """Reload metadata when another writer commits a SQLite revision or metadata is unloaded."""
        if self.metadata is not None and self.db.get_library_revision() == self._library_revision:
            return False
        metadata, revision = self.db.load_library_snapshot()
        if metadata is None:
            return False
        if self.metadata is not None and revision <= self._library_revision:
            return False
        # The same lock protects a writer from copying the model through saving
        # it. A refresh cannot change the expected revision of a staged write.
        return self._publish_snapshot(metadata, revision)

    def _is_cache_likely_stale(self, metadata: Optional[LibraryMetadata] = None) -> bool:
        """
        Return True if the cached library appears to be from a different machine/path:
        current OUTPUT_DIR is set but (almost) none of the cached tracks exist there.
        """
        if metadata is None:
            metadata = self.metadata
        if not metadata or not metadata.tracks:
            return False
        out = get_output_dir()
        if not out:
            try:
                out = os.environ.get("OUTPUT_DIR")
            except Exception:
                pass
        if not out:
            return False
        sample_size = min(25, len(metadata.tracks))
        step = max(1, len(metadata.tracks) // sample_size) if metadata.tracks else 1
        found = 0
        for i in range(0, len(metadata.tracks), step):
            if found >= 2:
                break
            if i >= sample_size * step:
                break
            t = metadata.tracks[i]
            if resolve_local_track_path(t):
                found += 1
        # Note: If we have 5+ tracks and none (or 1) exist at current path, cache is stale
        if len(metadata.tracks) >= 5 and found <= 1:
            return True
        return False

    def _load_from_cache(self, cache_path: Path) -> bool:
        """
        Load library metadata from local cache.
        
        Args:
            cache_path: Path to cached library.json file
            
        Returns:
            True if cache loaded successfully, False otherwise
        """
        try:
            if cache_path.exists():
                json_str = cache_path.read_text()
                self.metadata = LibraryMetadata.from_json(json_str)
                self._log(f"✓ Loaded library from cache (offline mode) - {len(self.metadata.tracks)} tracks")
                return True
            else:
                self._log("No cached library found.")
        except Exception as e:
            self._log(f"Failed to load cached library: {e}")
        return False
        
    def get_all_tracks(self) -> List[Track]:
        """
        Return all tracks, preferring the SQLite index for ordering.
        Falls back to in-memory metadata if the DB is empty or unavailable.
        """
        db_tracks = self.db.get_all_tracks()
        if db_tracks:
            return db_tracks
        return self.metadata.tracks if self.metadata else []

    def search(self, query: str) -> List[Track]:
        """
        Perform a fast search using the local database (FTS5 when available).
        Falls back to in-memory metadata only if the DB has not been populated yet.
        """
        try:
            return self.db.search_tracks(query)
        except Exception:
            return self.metadata.tracks if (self.metadata and not query) else []

    @serialized
    def remove_collection_item(self, item_id: str, *, keep_saved: bool) -> list[str] | None:
        """Remove every acquired file for an item, with explicit membership intent."""
        from shared.collection.items import Collection
        from shared.collection.library_dates import now
        from shared.collection.library_lifecycle import LibraryPersistenceError
        self.refresh_if_stale()
        target = Collection(self.db).removal_target(item_id)
        if target is None:
            return None
        file_ids, saved, can_stream = target
        if not file_ids and (keep_saved or not saved):
            return []
        if keep_saved and not can_stream:
            raise ValueError('This song has no online playback source')
        if self.metadata is None:
            raise LibraryPersistenceError('library_storage_unavailable')
        tracks = [track for track in self.metadata.tracks if track.id in file_ids]
        if {track.id for track in tracks} != file_ids:
            raise LibraryPersistenceError('library_conflict')
        if keep_saved and any(track.local_path for track in tracks):
            raise ValueError('This song uses an imported file')
        try:
            for track in tracks:
                retire(track, self.provider)
        except Exception as exc:
            raise LibraryPersistenceError('library_storage_unavailable') from exc
        candidate = replace(self.metadata, tracks=[track for track in self.metadata.tracks if track.id not in file_ids],
                            playlists=self.metadata.playlists.copy(), settings=deepcopy(self.metadata.settings),
                            version=self.metadata.version + 1, last_updated=now())
        if not self._save_metadata(metadata=candidate, collection_membership=(item_id, keep_saved)):
            raise LibraryPersistenceError(self.last_save_error)
        self._cleanup_retired(tracks)
        return [track.id for track in tracks]

    def _cleanup_retired(self, tracks):
        for track in tracks:
            try:
                if self.cache:
                    self.cache.remove_track(track.id)
            except Exception as exc:
                self._log(f"Library deletion committed; cache cleanup deferred: {exc}")
        if tracks:
            drain(self.provider)

    @serialized
    def delete_track(self, track: Track) -> bool:
        """
        Permanently delete a track from:
        1. Local cache
        2. Cloud storage (R2/S3)
        3. Library metadata
        """
        # Cached per account: never report an earlier, unrelated save's error.
        self.last_save_error = None
        try:
            self.refresh_if_stale()
            if not self.metadata or not self.metadata.get_track_by_id(track.id):
                return False
            retire(track, self.provider)
            candidate = replace(self.metadata, tracks=self.metadata.tracks.copy(),
                                playlists=self.metadata.playlists.copy(), settings=deepcopy(self.metadata.settings))
            candidate.remove_track(track.id)
            for name, ids in candidate.playlists.items():
                candidate.playlists[name] = [value for value in ids if value != track.id or track.item_id == value]
            candidate.version += 1
            if not self._save_metadata(metadata=candidate):
                return False
            self._cleanup_retired([track])
            return True
        except Exception as exc:
            self._log(f"Error deleting track: {exc}")
            self.last_save_error = self.last_save_error or "library_storage_unavailable"
            return False

    @serialized
    def nuke_library(self) -> bool:
        """Clear this account; retire only its now-unreferenced managed audio."""
        try:
            self.refresh_if_stale()
            for track in self.metadata.tracks if self.metadata else []:
                retire(track, self.provider)
            candidate = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
            if not self._save_metadata(metadata=candidate):
                return False
            drain(self.provider)
            return True
        except Exception as exc:
            self._log(f"Library clear failed: {exc}")
            return False

    @serialized
    def purge_missing_tracks(self) -> dict:
        """
        Remove tracks from metadata (and playlists/DB) whose audio file no longer exists
        in the current OUTPUT_DIR and, if a cloud provider is configured, in remote storage.
        Returns a summary dict: {"checked": N, "removed": M}.
        """
        self.refresh_if_stale()
        metadata = self.metadata
        if not metadata or not metadata.tracks:
            return {"checked": 0, "removed": 0}

        missing = []
        for track in metadata.tracks:
            if resolve_local_track_path(track):
                continue
            if self.provider:
                try:
                    if self.provider.file_exists(track_storage_key(track)):
                        continue
                except Exception:
                    # Keep the track when we cannot verify the remote object.
                    continue
            missing.append(track)

        if missing:
            removed_ids = {track.id for track in missing}
            removed_playlist_ids = {track.id for track in missing if track.item_id != track.id}
            playlists = {name: [pid for pid in ids if pid not in removed_playlist_ids]
                         for name, ids in metadata.playlists.items()}
            candidate = replace(metadata, tracks=[track for track in metadata.tracks if track.id not in removed_ids],
                                playlists=playlists, settings=deepcopy(metadata.settings),
                                version=metadata.version + 1)
            self.require_saved(metadata=candidate)

        return {"checked": len(metadata.tracks), "removed": len(missing)}
