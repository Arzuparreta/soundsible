"""Public image transport, run only in the separately supervised HTTP child."""
from http.cookiejar import DefaultCookiePolicy
import io
import threading

import requests
from requests.adapters import HTTPAdapter

_session = None
_session_lock = threading.Lock()
MAX_REMOTE_PIXELS = 4_000_000


def _client():
    """One pooled session for the child's threads: no cookies, no proxy, no netrc."""
    global _session
    with _session_lock:
        if _session is None:
            session = requests.Session()
            session.trust_env = False
            session.cookies.set_policy(DefaultCookiePolicy(allowed_domains=[]))
            session.mount('https://', HTTPAdapter(pool_maxsize=4))
            _session = session
        return _session


def fetch(url, video_id=None):
    """`(what the provider answered, the image bytes when it was a 200)`."""
    from shared.media.artwork_sources import safe_image_url
    from shared.media.artwork import MAX_BYTES
    from PIL import Image
    if not safe_image_url(url, video_id=video_id):
        raise ValueError('Untrusted artwork reference')
    with _client().get(url, stream=True, timeout=(3, 5), allow_redirects=False,
                       headers={'Accept-Encoding': 'identity'}) as response:
        result = {'status': response.status_code, 'retry_after': response.headers.get('Retry-After', '')[:256]}
        if response.status_code != 200:
            return result, b''
        if response.headers.get('Content-Encoding', 'identity').lower() not in ('', 'identity'):
            raise ValueError('Compressed artwork transfer is not supported')
        expected = response.headers.get('Content-Length')
        if expected is not None and (not expected.isdecimal() or int(expected) > MAX_BYTES):
            raise ValueError('Artwork exceeds byte limit')
        received = io.BytesIO()
        for chunk in iter(lambda: response.raw.read1(64 * 1024), b''):
            if received.tell() + len(chunk) > MAX_BYTES:
                raise ValueError('Artwork exceeds byte limit')
            received.write(chunk)
        data = received.getvalue()
        if expected is not None and len(data) != int(expected):
            raise ValueError('Incomplete artwork transfer')
    with Image.open(io.BytesIO(data)) as image:
        if image.width * image.height > MAX_REMOTE_PIXELS:
            raise ValueError('Remote artwork exceeds pixel limit')
        image.verify()
    return result, data
