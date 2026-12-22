"""Durable public observations and account-bound, authenticated selections.

Images remain optional. No client-supplied image URL becomes fetch authority.
"""
import base64
import hashlib
import hmac
import math
from email.utils import parsedate_to_datetime
import json
import os
import tempfile
import re
import threading
import time
import uuid
from urllib.parse import urlsplit

import requests

from shared.cooperative import write_behind
from shared.media.artwork_flow import Flights, Full, off_hub
from shared.runtime import get_config_dir
from shared.identity.user_context import require_user_id

_key_lock = threading.Lock()
_keys = {}
_fetches = Flights()
IMAGE_DEADLINE_SEC = 15


class ArtworkDeferred(requests.RequestException):
    def __init__(self, seconds, *, contacted=False):
        super().__init__('Artwork provider cooling down')
        self.seconds, self.contacted = seconds, contacted


def retry_delay(raw):
    try:
        delay = float(raw)
    except (ValueError, TypeError):
        try:
            delay = parsedate_to_datetime(raw).timestamp() - time.time()
        except (ValueError, TypeError, OverflowError):
            delay = 60
    return max(1, min(delay, 86400)) if math.isfinite(delay) else 60



def safe_image_url(url, *, video_id=None):
    if not isinstance(url, str) or len(url) > 2048:
        return False
    try:
        parsed = urlsplit(url)
        if parsed.scheme != 'https' or parsed.username or parsed.password or parsed.port not in (None, 443):
            return False
        if video_id:
            return (parsed.hostname in ('i.ytimg.com', 'img.youtube.com')
                    and re.fullmatch(r'[A-Za-z0-9_-]{11}', video_id) is not None
                    and re.fullmatch(r'/vi(?:_webp)?/' + re.escape(video_id)
                                     + r'/(?:maxresdefault|hq720|sddefault|hqdefault|mqdefault|default)\.(?:jpg|webp)', parsed.path) is not None)
        return (parsed.hostname == 'cdn-images.dzcdn.net'
                and re.fullmatch(r'/images/cover/[0-9a-f]{32}/[0-9]+x[0-9]+-[^/]+\.jpg', parsed.path) is not None
                and not parsed.query and not parsed.fragment)
    except ValueError:
        return False


def observe(video_id, candidates):
    """Remember useful bounded metadata already paid for by resolution.

    Nobody waits for it: the listener is waiting for the audio."""
    from shared.media.artwork import artwork_store
    values = [c for c in candidates[:8] if safe_image_url(c.get('url'), video_id=video_id)]
    if not values:
        return
    store = artwork_store()
    encoded = json.dumps(values, sort_keys=True)
    # The same video is resolved again whenever its stream expires. This is
    # also what `observed` answers until the write reaches the disk.
    if store.observations.get(video_id) == encoded:
        return
    store.observations.pop(video_id, None)
    store.observations[video_id] = encoded
    while len(store.observations) > 512:
        store.observations.pop(next(iter(store.observations)))
    kept = False
    try:
        kept = write_behind(_keep_observation, store, video_id, encoded)
    finally:
        if not kept:
            store.observations.pop(video_id, None)


def _keep_observation(store, video_id, encoded):
    try:
        _write_observation(store, video_id, encoded)
    except BaseException:
        store.observations.pop(video_id, None)  # The next resolution tries again.
        raise


def _write_observation(store, video_id, encoded):
    # Optional metadata: a busy index is a miss, never a wait.
    with store.connect(timeout=0) as db:
        db.execute('CREATE TABLE IF NOT EXISTS source_images (video_id TEXT PRIMARY KEY, candidates TEXT)')
        changed = db.execute('INSERT INTO source_images VALUES (?,?) ON CONFLICT(video_id) '
                             'DO UPDATE SET candidates=excluded.candidates WHERE candidates!=excluded.candidates',
                             (video_id, encoded)).rowcount
        if changed and db.execute("SELECT 1 FROM sqlite_master WHERE name='recovery_basis'").fetchone():
            db.execute('UPDATE recovery SET next_try=0 WHERE track_id IN '
                       '(SELECT track_id FROM recovery_basis WHERE video_id=?)', (video_id,))


def observed(video_id):
    from shared.media.artwork import artwork_store
    store = artwork_store()
    encoded = store.observations.get(video_id)
    if encoded is None:
        def load():
            with store.connect() as db:
                exists = db.execute("SELECT 1 FROM sqlite_master WHERE name='source_images'").fetchone()
                row = db.execute('SELECT candidates FROM source_images WHERE video_id=?', (video_id,)).fetchone() if exists else None
            return row[0] if row else None
        encoded = store.remembered(('observed', video_id), load)
    return json.loads(encoded) if encoded else []


def _key():
    path = get_config_dir() / '.artwork-selection-key'
    with _key_lock:
        key = _keys.get(path)
        if key is None:
            key = _keys[path] = off_hub(_read_or_create_key, path)
        return key


def _read_or_create_key(path):
    try:
        return path.read_bytes()
    except FileNotFoundError:
        pass
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, temporary = tempfile.mkstemp(prefix='.artwork-key-', dir=path.parent)
    try:
        with os.fdopen(fd, 'wb') as stream:
            value = os.urandom(32)
            stream.write(value)
            stream.flush()
            os.fsync(stream.fileno())
        try:
            os.link(temporary, path)
        except FileExistsError:
            return path.read_bytes()
        return value
    finally:
        os.unlink(temporary)


def selection(video_id, catalog_id, url):
    """Called only with server-validated provider data at the intake boundary."""
    if not safe_image_url(url):
        return None
    from shared.media.artwork import artwork_store
    store = artwork_store()

    def take_number():
        # Durable, or a number could be handed out twice and the later of two
        # choices would be taken for a replay of the first.
        with store.connect(durable=True) as db:
            db.execute('CREATE TABLE IF NOT EXISTS selection_sequence (singleton INTEGER PRIMARY KEY,seq INTEGER)')
            db.execute('INSERT OR IGNORE INTO selection_sequence VALUES (1,0)')
            db.execute('UPDATE selection_sequence SET seq=seq+1 WHERE singleton=1')
            return db.execute('SELECT seq FROM selection_sequence WHERE singleton=1').fetchone()[0]

    order = off_hub(take_number)
    body = json.dumps([require_user_id(), video_id, catalog_id, url, order], separators=(',', ':')).encode()
    payload = base64.urlsafe_b64encode(body).decode()
    return payload + '.' + hmac.new(_key(), body, hashlib.sha256).hexdigest()


def verify(token, video_id):
    try:
        if not isinstance(token, str) or len(token) > 4096:
            return None
        payload, signature = token.split('.')
        body = base64.b64decode(payload, altchars=b'-_', validate=True)
        if not hmac.compare_digest(signature, hmac.new(_key(), body, hashlib.sha256).hexdigest()):
            return None
        account, video, catalog, url, order = json.loads(body)
        if account == require_user_id() and video == video_id and safe_image_url(url):
            return url
    except (ValueError, TypeError, OSError):
        pass
    return None


def fetch_image(url, *, video_id=None, stop=None, background=False):
    """A public CDN image within an absolute budget, or None when there is none.

    A provider that asked for a pause or answered 404 is not contacted again
    until then. Callers after the same image share one download."""
    from shared.media.artwork import artwork_store
    if not safe_image_url(url, video_id=video_id):
        raise ValueError('Untrusted artwork reference')
    deadline = time.monotonic() + IMAGE_DEADLINE_SEC
    store = artwork_store()
    return _fetches.run((str(store.root), url, video_id),
                        lambda: _download(store, url, video_id, stop, background, deadline), deadline)


def _download(store, url, video_id, stop, background, deadline):
    from shared.media.artwork_worker import http_worker
    host = urlsplit(url).hostname

    def pauses():
        with store.connect() as db:
            db.execute('CREATE TABLE IF NOT EXISTS image_backoff (host TEXT PRIMARY KEY,next_try REAL)')
            db.execute('CREATE TABLE IF NOT EXISTS image_absent (url TEXT PRIMARY KEY,next_try REAL)')
            pause = db.execute('SELECT next_try FROM image_backoff WHERE host=?', (host,)).fetchone()
            absent = db.execute('SELECT next_try FROM image_absent WHERE url=?', (url,)).fetchone()
        return pause[0] if pause else 0, absent[0] if absent else 0

    def remember(table, column, key, until):
        with store.connect() as db:
            db.execute(f'INSERT INTO {table} VALUES (?,?) ON CONFLICT({column}) '
                       'DO UPDATE SET next_try=excluded.next_try', (key, until))

    pause, absent = off_hub(pauses)
    if absent > time.time():
        return None
    if pause > time.time():
        raise ArtworkDeferred(pause - time.time())
    try:
        result = http_worker.fetch(url, video_id=video_id, deadline=deadline, stop=stop,
                                   background=background, host=host)
    except Full as exc:
        raise ArtworkDeferred(1) from exc  # The provider was never contacted.
    except OSError as exc:
        raise requests.Timeout('Artwork transport failed or exceeded its deadline') from exc
    if result['status'] in (429, 503):
        delay = retry_delay(result['retry_after'] or '60')
        off_hub(remember, 'image_backoff', 'host', host, time.time() + delay)
        raise ArtworkDeferred(delay, contacted=True)
    if result['status'] == 404:
        off_hub(remember, 'image_absent', 'url', url, time.time() + 30 * 86400)
        return None
    if result['status'] != 200:
        raise requests.HTTPError('Artwork HTTP status ' + str(result['status']))
    return result['data']


def schedule_selection(track_id, video_id, token):
    """Persist intent without fetching anything. Replay cannot supersede newer intent."""
    from shared.media.artwork import artwork_store
    if not verify(token, video_id):
        return False
    account, store = require_user_id(), artwork_store()
    order = json.loads(base64.urlsafe_b64decode(token.split('.')[0]))[4]

    def write():
        # Durable: the download job that carried this choice ends once it is recorded.
        with store.connect(durable=True) as db:
            db.execute('CREATE TABLE IF NOT EXISTS selections (account TEXT,track_id TEXT,video_id TEXT,'
                       'token TEXT,attempts INTEGER,next_try REAL,issued INTEGER,lease TEXT,PRIMARY KEY(account,track_id))')
            db.execute('INSERT INTO selections VALUES (?,?,?,?,0,0,?,NULL) ON CONFLICT(account,track_id) '
                       'DO UPDATE SET token=excluded.token,video_id=excluded.video_id,attempts=0,next_try=0,'
                       'issued=excluded.issued,lease=NULL WHERE issued<excluded.issued',
                       (account, track_id, video_id, token, order))

    off_hub(write)
    return True


def adopt(track_id, video_id, token, *, stop=None):
    """One leased attempt; publish the override and complete it atomically."""
    from shared.media.artwork import CHOSEN, artwork_store
    url = verify(token, video_id)
    if not url:
        return False
    schedule_selection(track_id, video_id, token)
    store, account, lease = artwork_store(), require_user_id(), uuid.uuid4().hex

    def claim():
        """This attempt's number and the revision it may replace, or None."""
        with store.connect() as db:
            db.execute('BEGIN IMMEDIATE')
            pending = db.execute('SELECT attempts,next_try,token FROM selections WHERE account=? AND track_id=?',
                                 (account, track_id)).fetchone()
            if pending['token'] != token or pending['next_try'] > time.time():
                return None
            current = db.execute('SELECT source,revision FROM overrides WHERE account=? AND track_id=?',
                                 (account, track_id)).fetchone()
            original = db.execute('SELECT source FROM refs WHERE track_id=?', (track_id,)).fetchone()
            if (current and current['source'] in CHOSEN) or (not current and original and original['source'] in CHOSEN):
                db.execute('UPDATE selections SET attempts=-1,next_try=1e20,lease=NULL '
                           'WHERE account=? AND track_id=?', (account, track_id))
                return None
            attempts = pending['attempts'] + 1
            db.execute('UPDATE selections SET attempts=?,next_try=?,lease=? WHERE account=? AND track_id=?',
                       (attempts, time.time() + 60, lease, account, track_id))
        return attempts, current['revision'] if current else 0

    def give_back(attempts, delay):
        with store.connect() as db:
            db.execute('UPDATE selections SET attempts=?,next_try=?,lease=NULL '
                       'WHERE account=? AND track_id=? AND token=? AND lease=?',
                       (attempts, time.time() + delay, account, track_id, token, lease))

    claimed = off_hub(claim)
    if claimed is None:
        return False
    attempts, revision = claimed
    delay = 86400 if attempts >= 3 else 60 * 2 ** attempts
    try:
        data = fetch_image(url, stop=stop, background=True)
        if data and store.bind_override(track_id, store.put(data, background=True), 'catalog', automatic=True,
                                        expected_revision=revision, selection_token=token, selection_lease=lease):
            return True
    except ArtworkDeferred as exc:
        delay = max(delay, exc.seconds)
        if not exc.contacted:
            attempts -= 1
    except (requests.RequestException, ValueError, OSError):
        pass
    off_hub(give_back, attempts, delay)
    return False


def pending_selections(valid_ids=None, *, video_ids=None):
    """Keyset-paged cleanup ensures orphaned selections cannot starve a batch."""
    from shared.media.artwork import artwork_store
    account, store = require_user_id(), artwork_store()
    return off_hub(_pending_selections, store, account, valid_ids, video_ids)


def _pending_selections(store, account, valid_ids, video_ids):
    found, cursor = {}, ''
    with store.connect() as db:
        if not db.execute("SELECT 1 FROM sqlite_master WHERE name='selections'").fetchone():
            return {}
        for _ in range(8):  # bounded cleanup; later sweeps continue removing old rows
            rows = db.execute('SELECT track_id,video_id,token FROM selections '
                              'WHERE account=? AND next_try<=? AND track_id>? ORDER BY track_id LIMIT 64',
                              (account, time.time(), cursor)).fetchall()
            if not rows:
                break
            for row in rows:
                cursor = row['track_id']
                if ((valid_ids is not None and row['track_id'] not in valid_ids)
                        or (video_ids is not None and video_ids.get(row['track_id']) != row['video_id'])):
                    db.execute('DELETE FROM selections WHERE account=? AND track_id=? AND token=?',
                               (account, row['track_id'], row['token']))
                    continue
                found[row['track_id']] = dict(row)
                if len(found) >= 8:
                    return found
    return found
