"""Account-owned artist/album bookmarks, independent of files and song holdings."""
from datetime import datetime, timezone
from hashlib import sha256
import json
import unicodedata
from urllib.parse import parse_qs, quote, urlencode, urlsplit

from shared.atomic_file import publish, text_pieces
from shared.collection.library_lifecycle import serialized, LibraryPersistenceError
from shared.providers.deezer import is_placeholder_image
from shared.identity.user_context import user_config_dir
from shared.main.refs import catalog_album, catalog_artist
from shared.refs import Ref


def catalog_bookmark(ref: Ref) -> dict:
    """The bookmark record and keys used by both Pages and Commands."""
    if ref.kind == "catalog_artist" and (entity := catalog_artist(ref.id)):
        kind, name, artist = "artist", entity["name"], ""
        params = [("view", "discover")]
    elif ref.kind == "catalog_album" and (entity := catalog_album(ref.id)):
        kind, name, artist = "album", entity["title"], entity["artist"] or ""
        params = [("artist", artist), ("view", "discover")]
    else:
        raise ValueError("Unknown artist or album")
    if entity["provider_id"]:
        params.append(("deezer_id", entity["provider_id"]))
    segment = quote(unicodedata.normalize("NFC", name), safe="!~*'()")
    return normalise({"kind": kind, "name": name, "artist": artist,
                      "destination": f"/{kind}/{segment}?{urlencode(params)}"})


def library_bookmark(ref: Ref, entity: dict) -> dict:
    """The bookmark record for an exact local catalog entry."""
    artist = ref.kind == "artist"
    name = entity["name"] if artist else (entity.get("title") or entity["album"])
    segment = quote(unicodedata.normalize("NFC", name), safe="!~*'()")
    params = urlencode({"view": "library", f"{ref.kind}_id": ref.id})
    return normalise({"kind": ref.kind, "name": name, "artist": "" if artist else entity.get("album_artist") or "",
                      "destination": f"/{ref.kind}/{segment}?{params}"})


def bookmark_for_reference(ref: Ref) -> dict:
    if ref.kind not in ("artist", "album"):
        return catalog_bookmark(ref)
    # A bookmark can outlive the local catalog entity. Keep it removable.
    key = f"{ref.kind}:library:{ref.id}"
    if entry := next((entry for entry in get_entries() if key in entry["keys"]), None):
        return entry
    from shared.collection.user_cores import refreshed_library

    db = refreshed_library().db
    entity = (db.get_artist(ref.id) if ref.kind == "artist" else db.get_album(ref.id)) if db else None
    if not entity:
        raise ValueError("Unknown artist or album")
    return library_bookmark(ref, entity)


def normalise(raw):
    if not isinstance(raw, dict) or raw.get('kind') not in ('artist', 'album'):
        raise ValueError('kind must be artist or album')
    entry = {'kind': raw['kind']}
    for field in ('name', 'artist', 'cover', 'destination'):
        value = raw.get(field, '')
        if not isinstance(value, str) or len(value) > 4096:
            raise ValueError(f'Invalid {field}')
        entry[field] = value.strip()
    if not entry['name']:
        raise ValueError('name is required')
    if is_placeholder_image(entry['cover']):
        # Deezer's grey silhouette is no picture: without it the card draws its
        # own placeholder and a later save can supply the real one.
        entry['cover'] = ''
    path = urlsplit(entry['destination'])
    if path.scheme or path.netloc or not path.path.startswith(f"/{entry['kind']}/") or path.fragment:
        raise ValueError('Invalid destination')
    query = parse_qs(path.query)
    # Keep exact entity identities; names are only unresolved navigation references.
    keys = []
    for param, namespace in ((f"{entry['kind']}_id", 'library'), ('deezer_id', 'deezer')):
        values = query.get(param, [])
        if len(values) > 1:
            raise ValueError('Ambiguous identity')
        if values:
            keys.append(f"{entry['kind']}:{namespace}:{values[0]}")
    if not keys:
        reference = json.dumps([entry['kind'], entry['name'], entry['artist']], ensure_ascii=False)
        keys = [f"{entry['kind']}:reference:{sha256(reference.encode()).hexdigest()}"]
    entry['keys'] = keys
    return entry


def get_entries():
    path = user_config_dir() / 'saved_entities.json'
    try:
        payload = json.loads(path.read_text(encoding='utf-8'))
        entries = payload['entities']
        if not isinstance(entries, list):
            raise ValueError('Invalid entities')
        for entry in entries:
            normalise(entry)
            if is_placeholder_image(entry.get('cover')):
                # Saved before the silhouette was recognised as no picture.
                entry['cover'] = ''
            if (not isinstance(entry.get('keys'), list) or not entry['keys']
                    or any(not isinstance(key, str) for key in entry['keys'])
                    or not isinstance(entry.get('id'), str)
                    or not isinstance(entry.get('added_at'), str)):
                raise ValueError('Invalid identity')
        return entries
    except FileNotFoundError:
        return []
    except (OSError, ValueError, KeyError, TypeError) as exc:
        # Never overwrite an unreadable collection with an empty one.
        raise LibraryPersistenceError() from exc


@serialized
def set_saved(raw, saved):
    entry = normalise(raw)
    if not isinstance(saved, bool):
        raise ValueError('saved must be boolean')
    entries = get_entries()
    matches = [item for item in entries if set(item['keys']) & set(entry['keys'])]
    if saved and matches:
        # Idempotent saves preserve order and enrich known aliases only.
        first = matches[0]
        for field in ('artist', 'cover'):
            if not entry[field]:
                entry[field] = first.get(field, '')
        entry['keys'] = list(dict.fromkeys(key for item in [*matches, entry] for key in item['keys']))
        entry['added_at'] = first['added_at']
        entry['id'] = first['id']
        entries = [entry if item is first else item for item in entries if item is first or item not in matches]
    elif saved:
        entry['id'] = sha256(entry['keys'][0].encode()).hexdigest()
        entry['added_at'] = datetime.now(timezone.utc).isoformat()
        entries.insert(0, entry)
    else:
        entries = [item for item in entries if item not in matches]
    try:
        publish(user_config_dir() / 'saved_entities.json', text_pieces([json.dumps({'entities': entries}, ensure_ascii=False)]))
    except OSError as exc:
        raise LibraryPersistenceError() from exc
    return entries
