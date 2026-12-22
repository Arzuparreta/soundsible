import concurrent.futures
import os
import tempfile
import threading
import time

from shared.constants import DEFAULT_CACHE_DIR
from shared.media.audio_files import AudioProcessor
from shared.media.artwork_flow import Flights, off_hub

#: Longest wait for another request already reading the same file's tags.
_EXTRACTION_SEC = 30


class CoverFetchManager:
    _instance = None
    
    @classmethod
    def get_instance(cls):
        if not cls._instance:
            cls._instance = cls()
        return cls._instance

    def __init__(self):
        self.callbacks = {} # Note: Map track_id -> list of callbacks(path)
        self.lock = threading.Lock()
        
        self.covers_dir = os.path.join(os.path.expanduser(DEFAULT_CACHE_DIR), "covers")
        os.makedirs(self.covers_dir, exist_ok=True)
        
        # Note: Bounded thread pool
        self.executor = concurrent.futures.ThreadPoolExecutor(max_workers=4, thread_name_prefix="CoverWorker")
        self.submitted_tracks = set() # Note: Track ids currently in pool
        self._extractions = Flights()

    def _extract(self, track_id, source_path) -> str | None:
        """The embedded artwork of a file as a file in the cache, or None.

        A tag read from a slow network share never yields, so it runs off the
        loop (#492), together with the write. The pool and a cover request
        often want the same track at once: they share one read."""
        dest_path = os.path.join(self.covers_dir, f"{track_id}.jpg")

        def extract():
            if os.path.exists(dest_path):
                return dest_path
            data = AudioProcessor.extract_cover_art(source_path)
            if not data:
                return None
            # Published whole: another request may look while this one writes.
            handle, temporary = tempfile.mkstemp(dir=self.covers_dir, prefix=".cover-")
            try:
                with os.fdopen(handle, "wb") as output:
                    output.write(data)
                os.replace(temporary, dest_path)
            finally:
                if os.path.exists(temporary):
                    os.unlink(temporary)
            return dest_path

        return self._extractions.run(track_id, lambda: off_hub(extract), time.monotonic() + _EXTRACTION_SEC)

    def get_cached_path(self, track_id):
        from shared.media.artwork import artwork_store
        store = artwork_store()
        ref = store.ref(track_id)
        if ref:
            return store.path(track_id)
        path = os.path.join(self.covers_dir, f"{track_id}.jpg")
        if os.path.exists(path):
            return path
        return None

    def request_cover(self, track, embedded_cache_info=None, callback=None):
        """
        Request a cover for a track.
        Callback receives: (cover_path)
        """
        # Note: 1. Check smart cache (fastest)
        path = self.get_cached_path(track.id)
        if path:
             if callback:
                 with self.lock:
                    if track.id not in self.callbacks:
                        self.callbacks[track.id] = []
                    self.callbacks[track.id].append(callback)
                 self.executor.submit(self._notify_success, track.id, path)
             return

        # Note: 2. Register callback
        if callback:
            with self.lock:
                if track.id not in self.callbacks:
                    self.callbacks[track.id] = []
                self.callbacks[track.id].append(callback)

        # Note: 3. Submit to pool if not already running
        with self.lock:
            if track.id not in self.submitted_tracks:
                self.submitted_tracks.add(track.id)
                self.executor.submit(self._process_track, track, embedded_cache_info)

    def _process_track(self, track, embedded_path):
        try:
            dest_path = os.path.join(self.covers_dir, f"{track.id}.jpg")
            
            # Note: Double check if appeared while waiting
            if os.path.exists(dest_path):
                self._notify_success(track.id, dest_path)
                return

            # Note: Embedded art
            if embedded_path and os.path.exists(embedded_path):
                try:
                    self._extract(track.id, embedded_path)
                except Exception:
                    pass

            if os.path.exists(dest_path):
                self._notify_success(track.id, dest_path)

        except Exception as e:
            print(f"Error processing cover for {track.title}: {e}")
        finally:
            with self.lock:
                self.submitted_tracks.discard(track.id)

    def _notify_success(self, track_id, cover_path):
        with self.lock:
            cbs = self.callbacks.pop(track_id, [])
        for cb in cbs:
            try:
                cb(cover_path)
            except Exception:
                pass

    def extract_now(self, track, source_path) -> str | None:
        """Pull the embedded artwork out of a file, synchronously, and cache it.

        `request_cover` is the asynchronous path the UI uses: it returns
        immediately and fills the cache behind the listener. A route serving
        one cover cannot return "later", so it comes through here instead —
        same directory, same filename, so whichever runs first serves both.
        """
        from shared.media.artwork import artwork_store
        store = artwork_store()
        ref = store.effective_ref(track.id)
        if getattr(track, "cover_source", None) == "none" or (ref and ref["source"] == "none"):
            return None
        if ref:
            return store.effective_path(track.id)
        if not source_path or str(source_path).startswith("http"):
            return None
        try:
            path = self._extract(track.id, str(source_path))
            if path:
                store.bind(track.id, store.put_file(path), getattr(track, "cover_source", None), only_missing=True)
            return path
        except Exception:
            return None


