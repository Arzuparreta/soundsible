"""Shared musical identity and playback-source classification.

Discovery, lyrics, YouTube resolution, and lossless lookup all see slightly
different metadata for the same recording.  This module keeps two questions
separate:

* which song/version is this?
* how trustworthy is this particular upload as the playback source?

Presentation labels such as "official video" and "lyrics" are stripped from
the canonical title. Recording labels such as "live" and "remix" are retained.
"""

from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass
import re
from typing import Any

from shared.identification import Agreement, compare_ids
from shared.text_utils import match_tokens, strip_brackets, strip_featuring

RECORDING_ID_PRIORITY = ("isrc", "mbid", "deezer_id")


def recording_ids(row: Mapping[str, Any]) -> dict[str, str]:
    """Recording references, independent of the release and its playback source."""
    external = row.get("external_ids")
    if not isinstance(external, Mapping):
        external = {}
    refs = {}
    for field in ("deezer_id", "isrc", "musicbrainz_id", "mbid"):
        value = row.get(field) or external.get(field)
        if not isinstance(value, (str, int)) or isinstance(value, bool):
            continue
        value = str(value).strip().lower()
        if field == "isrc":
            value = re.sub(r"[\s-]", "", value)
        if value:
            refs.setdefault("mbid" if field == "musicbrainz_id" else field, value[:160])
    return refs


def track_external_ids(track: Any) -> dict[str, str]:
    return {field: value for field in ("youtube_id", "isrc", "musicbrainz_id")
            if (value := getattr(track, field, None))}


def recordings_conflict(left: Mapping[str, str], right: Mapping[str, str]) -> bool:
    """Portable IDs can corroborate different Deezer entries for the same recording."""
    return compare_ids(left, right, RECORDING_ID_PRIORITY) is Agreement.CONFLICT


def same_recording(left: Mapping[str, str], right: Mapping[str, str]) -> bool:
    return bool(left.items() & right.items()) and not recordings_conflict(left, right)


def candidate_keys(row: Mapping[str, Any]) -> set[str]:
    """Namespaced recording references and the frontend's playback exclusion IDs."""
    refs = recording_ids(row)
    external = row.get("external_ids")
    values = [
        row.get(field) for field in
        ("recommendation_identity", "track_id", "youtube_id", "discovery_youtube_id", "id")
    ]
    if isinstance(external, Mapping):
        values.append(external.get("youtube_id"))
    if not refs:
        values.append(row.get("canonical_identity"))
    return {key for value in values if value and (key := str(value).strip())} | {
        f"music:{field.removesuffix('_id')}:{value}" for field, value in refs.items()
    }

_SPACE_RE = re.compile(r"\s+")
_BRACKET_RE = re.compile(r"\s*[\[(]([^\])]+)[\])]\s*")
_SEPARATOR_RE = re.compile(r"\s+(?:-|–|—|\|)\s+")
_CHANNEL_SUFFIX_RE = re.compile(
    r"(?:\s*[-–—]\s*|\s+|(?=[(\[]))?(?:[(\[]\s*)?"
    r"(?:official(?:\s+music)?|oficial|topic|vevo)(?:\s*[)\]])?\s*$",
    re.IGNORECASE,
)
_TRAILING_PRESENTATION_RE = re.compile(
    r"(?:\s*[-–—|:]\s*)?(?:official|oficial)?\s*"
    r"(?:music\s+)?(?:audio|video|music\s+video|lyric\s+video|lyrics?|"
    r"videoclip|letras?|subtitulado|sub\s+espa(?:n|ñ)ol)"
    r"(?:\s+(?:official|oficial))?\s*$",
    re.IGNORECASE,
)

PRESENTATION_TOKENS = frozenset(
    {
        "4k",
        "audio",
        "clip",
        "full",
        "hd",
        "hq",
        "letra",
        "letras",
        "lyric",
        "lyrics",
        "music",
        "official",
        "oficial",
        "subtitulado",
        "video",
        "videoclip",
    }
)
# What makes a recording another version of a song, one marker each with the
# ways titles write it. The one list identity keys, YouTube resolution and
# lyrics read; a remaster is the same recording and is not here.
VERSION_MARKERS: dict[str, tuple[str, ...]] = {
    "live": ("live", "en directo", "en vivo", "directo"),
    "cover": ("cover",),
    "karaoke": ("karaoke",),
    "instrumental": ("instrumental",),
    "remix": ("remix",),
    "acoustic": ("acoustic", "acustico"),
    "unplugged": ("unplugged",),
    "sped up": ("sped up",),
    "slowed": ("slowed",),
    "nightcore": ("nightcore",),
    "8d": ("8d",),
    "reverb": ("reverb",),
    "tribute": ("tribute",),
    "medley": ("medley",),
    "mashup": ("mashup",),
    "parody": ("parody",),
    "backing track": ("backing track",),
    "acapella": ("acapella", "a cappella", "a capela"),
    "extended": ("extended",),
    "radio edit": ("radio edit",),
    "club mix": ("club mix",),
    "vip mix": ("vip mix",),
    "demo": ("demo",),
    "trailer": ("trailer",),
    "teaser": ("teaser",),
    "snippet": ("snippet",),
    "preview": ("preview",),
}
_MARKER_SPELLINGS = {
    marker: tuple(" " + " ".join(match_tokens(word)) + " " for word in words)
    for marker, words in VERSION_MARKERS.items()
}
MARKER_WORDS = frozenset(t for words in VERSION_MARKERS.values() for word in words for t in match_tokens(word))


def version_markers(text: Any) -> frozenset[str]:
    """The versions a title states: ``Song (En Directo)`` is ``{"live"}``."""
    folded = " " + " ".join(match_tokens(text)) + " "
    return frozenset(m for m, spellings in _MARKER_SPELLINGS.items() if any(sp in folded for sp in spellings))


# Words too common in band names to say two artists are different ones.
_NAME_FILLER = frozenset({"the", "and", "los", "las", "les", "die", "der", "el", "la", "le", "de", "y"})


# Words an upload adds around a song's title that do not make it another
# recording: how it is presented, and a remaster of the same master.
_NEUTRAL_WORDS = PRESENTATION_TOKENS | frozenset({
    "mv", "visual", "visualizer", "visualiser", "officiel", "remaster", "remastered", "remasterizado",
    "remasterizada", "quality", "high", "version", "versión", "ost",
})


def plain_words(words: frozenset[str]) -> frozenset[str]:
    """A title's words without presentation labels and numbers (years, remaster dates)."""
    return frozenset(w for w in words if w not in _NEUTRAL_WORDS and not w.isdigit())


def song_title_words(text: Any) -> tuple[frozenset[str], frozenset[str]]:
    """A song title's words outside its brackets, and all of them.

    Guest credits and version markers are left out: they are read as their own
    dimensions, not as words of the title.
    """
    clean = strip_featuring(text)
    every = frozenset(t for t in match_tokens(clean) if t not in MARKER_WORDS)
    core = frozenset(t for t in match_tokens(strip_brackets(clean)) if t not in MARKER_WORDS)
    return core or every, every


def artist_name_words(name: Any) -> frozenset[str]:
    """The words that tell one artist's name from another's."""
    return frozenset(t for t in match_tokens(name) if len(t) > 1 and t not in _NAME_FILLER)


SOURCE_RANK = {
    "official_audio": 70,
    "artist_audio": 65,
    "official_video": 55,
    "official_lyrics": 48,
    "artist_upload": 45,
    "unverified": 30,
    "third_party_lyrics": 15,
}


def fold_music_text(value: Any) -> str:
    """The words of a name as every matcher reads them (`match_tokens`), one space apart."""
    return " ".join(match_tokens(value))


def _strip_presentation_groups(value: str) -> str:
    def replace(match: re.Match[str]) -> str:
        tokens = set(fold_music_text(match.group(1)).split())
        return " " if tokens and tokens <= PRESENTATION_TOKENS else match.group(0)

    cleaned = _BRACKET_RE.sub(replace, value or "")
    previous = None
    while cleaned != previous:
        previous = cleaned
        cleaned = _TRAILING_PRESENTATION_RE.sub("", cleaned).strip()
    return _SPACE_RE.sub(" ", cleaned).strip(" -–—|:")


def clean_artist(value: Any) -> str:
    raw = str(value or "").strip()
    return _SPACE_RE.sub(" ", _CHANNEL_SUFFIX_RE.sub("", raw)).strip(" -–—|:")


def _artist_matches(left: Any, right: Any) -> bool:
    a = fold_music_text(clean_artist(left))
    b = fold_music_text(clean_artist(right))
    if not a or not b:
        return False
    return a == b or (len(a) >= 4 and a in b) or (len(b) >= 4 and b in a)


@dataclass(frozen=True)
class MusicIdentity:
    artist: str
    title: str
    versions: frozenset[str]
    source_kind: str
    source_rank: int

    @property
    def key(self) -> str:
        versions = ",".join(sorted(self.versions))
        return f"{fold_music_text(self.artist)}\x00{fold_music_text(self.title)}\x00{versions}"


def canonical_music_identity(
    artist: Any,
    title: Any,
    *,
    channel: Any = "",
    authoritative: bool = False,
    source_title: Any = "",
) -> MusicIdentity:
    """Which song this is, and how trustworthy the upload playing it is.

    ``authoritative`` marks ``artist`` and ``title`` as musical metadata — a
    library track, a catalog row, tags the provider supplied — rather than an
    upload to interpret: neither is parsed nor stripped. ``source_title`` is the
    title of the upload itself when ``title`` is not; only the source
    classification reads it, since catalog metadata cannot say whether a video
    is official audio or a lyric video.
    """
    raw_title = str(title or "").strip()
    raw_channel = str(channel or artist or "").strip()
    supplied_artist = str(artist or "").strip()
    channel_artist = clean_artist(raw_channel)
    supplied_clean = clean_artist(supplied_artist)
    title_artist = ""

    if authoritative and supplied_artist:
        canonical_artist = supplied_artist
        canonical_title = raw_title
    else:
        clean_title = _strip_presentation_groups(raw_title)
        parts = _SEPARATOR_RE.split(clean_title, maxsplit=1)
        if len(parts) == 2 and parts[0].strip() and parts[1].strip():
            # Positional, and therefore a guess: "Artist - Song" is the convention,
            # but uploaders write "Song - Artist" often enough that this files those
            # tracks under the wrong name with no signal that it happened. Settling
            # it needs a provider lookup, which this function deliberately cannot
            # do — see the roadmap entry on orientation by lookup.
            title_artist, clean_title = parts[0].strip(), parts[1].strip()

        # Related-video rows put the uploader in `artist`. A title prefix is better
        # song metadata whenever that uploader is not the named artist.
        if title_artist and not _artist_matches(title_artist, channel_artist):
            canonical_artist = title_artist
        else:
            canonical_artist = title_artist or supplied_clean or channel_artist
        canonical_title = _strip_presentation_groups(clean_title) or raw_title

    versions = version_markers(raw_title)
    folded_title = fold_music_text(source_title or raw_title)
    folded_channel = fold_music_text(raw_channel)
    # The uploader cannot certify itself as the artist. Ownership needs
    # independent song metadata: an explicit expected artist or the title's
    # "Artist - Track" prefix.
    artist_owned = _artist_matches(title_artist or supplied_clean, channel_artist)
    topic = bool(re.search(r"(?:^|\s)topic$", folded_channel))
    vevo = "vevo" in folded_channel
    official_audio = bool(re.search(r"\bofficial\s+audio\b|\baudio\s+oficial\b", folded_title))
    official_video = bool(
        re.search(r"\bofficial\s+(?:music\s+)?video\b|\bvideo\s+oficial\b", folded_title)
    )
    lyric = bool(re.search(r"\blyrics?\b|\bletras?\b|\bvideolyric\b", folded_title))
    official = "official" in folded_title or "oficial" in folded_title

    if topic or (official_audio and (artist_owned or vevo)):
        source_kind = "official_audio"
    elif artist_owned and ("audio" in folded_title or not (official_video or lyric)):
        source_kind = "artist_audio"
    elif (official_video or vevo) and (artist_owned or vevo):
        source_kind = "official_video"
    elif lyric and official and artist_owned:
        source_kind = "official_lyrics"
    elif artist_owned:
        source_kind = "artist_upload"
    elif lyric:
        source_kind = "third_party_lyrics"
    else:
        source_kind = "unverified"

    return MusicIdentity(
        artist=canonical_artist or supplied_clean or raw_channel,
        title=canonical_title,
        versions=versions,
        source_kind=source_kind,
        source_rank=SOURCE_RANK[source_kind],
    )


def synced_lyrics_safe(source_kind: str | None) -> bool:
    """Whether album-timed LRC is safe for this playback-source class."""
    return source_kind in {"official_audio", "artist_audio"}


def youtube_music_metadata(row: dict) -> dict:
    """The song a YouTube row is, read once from what the row already carries.

    Every surface that turns an upload into music — search, related mixes, a
    pasted link, the planners — asks this instead of keeping its own rules, so
    one video cannot be "Extremoduro" in one place and "Extremoduro (Oficial)"
    in another. Nothing is fetched.

    The performer is the provider's structured ``artist``/``artists`` when the
    extractor says it sent one (``artist_metadata_explicit``). Otherwise it is
    read off the upload: an "Artist - Song" title, or the channel without its
    "Official"/"Topic"/"VEVO" label. Rows cached before this existed copied the
    channel into ``artist``; a distinct value there still counts as explicit.
    The result is idempotent, so a row adapted at extraction reads the same
    when it comes back out of a cache.
    """
    channel = str(row.get("channel") or row.get("uploader") or "")
    upload_title = str(row.get("source_title") or row.get("title") or "")
    structured = row.get("artists") or row.get("artist")
    artists = [str(x) for x in structured if x] if isinstance(structured, (list, tuple)) else None
    artist = ", ".join(artists) if artists else str(structured or "")
    explicit = bool(artist) and bool(row.get("artist_metadata_explicit", artist != channel))
    title = str(row.get("track") or (row.get("title") if explicit else upload_title) or "Unknown")
    identity = canonical_music_identity(
        artist if explicit else "",
        title,
        channel=channel or artist,
        authoritative=explicit,
        source_title=upload_title,
    )
    return {
        "title": identity.title,
        "artist": identity.artist,
        "artists": artists,
        "artist_metadata_explicit": explicit,
        # A cleaned label ("X - Topic" -> "X") or a title prefix names a
        # performer; a bare channel name might be anyone's upload.
        "artist_is_channel": not explicit and identity.artist == (channel or artist),
        "source_title": upload_title or title,
        "source_artist": str(row.get("source_artist") or channel or artist),
        "canonical_identity": identity.key,
        "playback_source_kind": identity.source_kind,
    }


def adapt_youtube_rows(rows: list[dict]) -> list[dict]:
    """Cached related-mix rows as fresh extraction would return them today."""
    return [{**row, **youtube_music_metadata(row)} for row in rows]
