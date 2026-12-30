"""
Music Folder Watcher.
Monitors configured directories and triggers the scanner on changes.
"""

import logging
import threading
from pathlib import Path
from watchdog.observers import Observer
from watchdog.events import FileSystemEventHandler
from shared.collection.models import PlayerConfig

logger = logging.getLogger(__name__)


class MusicFolderHandler(FileSystemEventHandler):
    def __init__(self, scan_callback):
        self.scan_callback = scan_callback
        self._lock = threading.Lock()
        self.debounce_timer = None
        self.debounce_delay = 5.0  # Note: Seconds to wait after last event before scanning

    def on_modified(self, event):
        if not event.is_directory and self._is_audio(event.src_path):
            self._trigger_scan(Path(event.src_path).parent)

    def on_created(self, event):
        if not event.is_directory and self._is_audio(event.src_path):
            self._trigger_scan(Path(event.src_path).parent)

    def _is_audio(self, path: str) -> bool:
        from shared.media.audio_files import AudioProcessor
        return AudioProcessor.is_supported_format(path)

    def _trigger_scan(self, path: Path):
        """Trigger scan with debouncing to avoid multiple hits for one folder move."""
        def run_scan():
            try:
                self.scan_callback(str(path))
            except Exception:
                logger.warning("Watcher: scan callback failed for %s", path, exc_info=True)

        with self._lock:
            if self.debounce_timer:
                self.debounce_timer.cancel()
            timer = threading.Timer(self.debounce_delay, run_scan)
            timer.daemon = True
            self.debounce_timer = timer
            timer.start()

    def cancel(self):
        with self._lock:
            if self.debounce_timer:
                self.debounce_timer.cancel()
                self.debounce_timer = None


class LibraryWatcher:
    def __init__(self, config: PlayerConfig, *, scan_callback):
        self.config = config
        self.observer = Observer()
        self.handler = MusicFolderHandler(scan_callback)
        self.started = False

    def is_alive(self) -> bool:
        return bool(self.started and self.observer.is_alive())

    def start(self):
        """Start monitoring all configured folders."""
        from shared.path_resolver import register_scan_roots

        register_scan_roots(self.config.watch_folders)
        watched_count = 0
        for folder in self.config.watch_folders:
            path = Path(folder).expanduser().resolve()
            if path.exists():
                self.observer.schedule(self.handler, str(path), recursive=True)
                watched_count += 1

        if watched_count > 0:
            self.observer.start()
            self.started = True

    def stop(self):
        self.handler.cancel()
        if self.started:
            self.observer.stop()
            self.observer.join(timeout=5)
            self.started = False
