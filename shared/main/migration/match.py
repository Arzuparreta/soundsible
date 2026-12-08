"""Which library track a row of somebody's export is.

Each candidate is compared with the row on the dimensions both can state —
ISRC, title, artist, album and running time — each one agreeing, conflicting
or unable to tell (`shared.identification`). The answer is a level, not a sum
of weights:

- the same recording: one ISRC, or title and artist both agree with nothing
  else conflicting;
- worth confirming: title and artist agree but the album or the running time
  says otherwise, or one of the two agrees and the other cannot tell;
- not this track: anything else, and any conflict on title or artist.

The levels keep the stored 0–1 scale (`AUTO_ACCEPT_THRESHOLD`,
`CONFIRM_THRESHOLD`) so saved jobs and their review screens read the same.
"""

from __future__ import annotations

from collections import defaultdict
from dataclasses import dataclass
from typing import Iterable, Mapping, Optional

from shared.identification import SAME_AUDIO, Agreement, compare_duration, compare_words
from shared.main.migration.models import SourceTrack
from shared.models import Track
from shared.text_utils import match_tokens, strip_featuring

AUTO_ACCEPT_THRESHOLD = 0.95
CONFIRM_THRESHOLD = 0.90
_SAME = 1.0
_CONFIRM = 0.90


def normalize_tokens(text: str) -> str:
    """A name as the words it is written with, credits for guests left out."""
    return " ".join(match_tokens(strip_featuring(text)))


def _words(text: str) -> frozenset[str]:
    return frozenset(normalize_tokens(text).split())


def compare_track(source: SourceTrack, local: Track) -> dict[str, Agreement]:
    """One library track against one export row, dimension by dimension."""
    dims = {
        "title": compare_words(_words(source.title), _words(local.title)),
        "artist": compare_words(_words(source.artist), _words(local.artist or local.album_artist)),
        "album": compare_words(_words(source.album), _words(local.album)),
        "duration": compare_duration(source.duration, local.duration, SAME_AUDIO),
    }
    isrc, local_isrc = str(source.isrc or "").casefold(), str(getattr(local, "isrc", None) or "").casefold()
    if isrc and isrc == local_isrc:
        # Another ISRC is no conflict: one recording carries a code per release.
        dims["isrc"] = Agreement.AGREE
    return dims


def match_level(dims: Mapping[str, Agreement]) -> float:
    """How surely the track is the row: `_SAME`, `_CONFIRM` or 0."""
    if dims.get("isrc") is Agreement.AGREE:
        return _SAME
    title, artist = dims.get("title"), dims.get("artist")
    if Agreement.CONFLICT in (title, artist):
        return 0.0
    if title is Agreement.AGREE and artist is Agreement.AGREE:
        others = (dims.get("album"), dims.get("duration"))
        return _CONFIRM if Agreement.CONFLICT in others else _SAME
    if Agreement.AGREE in (title, artist):
        return _CONFIRM
    return 0.0


@dataclass
class MatchResult:
    source_index: int
    source: SourceTrack
    confidence: float
    matched_track_id: Optional[str]
    auto_accept: bool
    needs_confirmation: bool

    def to_dict(self) -> dict:
        return {
            "source_index": self.source_index,
            "source_title": self.source.title,
            "source_artist": self.source.artist,
            "source_album": self.source.album,
            "confidence": round(self.confidence, 4),
            "matched_track_id": self.matched_track_id,
            "auto_accept": self.auto_accept,
            "needs_confirmation": self.needs_confirmation,
        }


class LibraryMatcher:
    """Exact indexes first; comparison only on bounded candidate buckets."""

    def __init__(self, tracks: Iterable[Track], *, exclude_podcasts: bool = True):
        self.tracks = [
            track
            for track in tracks
            if not (exclude_podcasts and getattr(track, "media_kind", None) == "podcast_episode")
        ]
        self.by_isrc: dict[str, list[Track]] = defaultdict(list)
        self.by_title_artist: dict[tuple[str, str], list[Track]] = defaultdict(list)
        self.by_title: dict[str, list[Track]] = defaultdict(list)
        self.by_artist: dict[str, list[Track]] = defaultdict(list)
        self.by_token: dict[str, list[Track]] = defaultdict(list)
        for track in self.tracks:
            title = normalize_tokens(track.title)
            artist = normalize_tokens(track.artist or track.album_artist)
            isrc = str(getattr(track, "isrc", None) or "").casefold()
            if isrc:
                self.by_isrc[isrc].append(track)
            self.by_title_artist[(title, artist)].append(track)
            self.by_title[title].append(track)
            self.by_artist[artist].append(track)
            for token in set(title.split()[:4] + artist.split()[:3]):
                if len(token) >= 3:
                    self.by_token[token].append(track)

    def candidates(self, source: SourceTrack) -> list[Track]:
        if source.isrc and source.isrc.casefold() in self.by_isrc:
            return self.by_isrc[source.isrc.casefold()]
        title = normalize_tokens(source.title)
        artist = normalize_tokens(source.artist)
        exact = self.by_title_artist.get((title, artist))
        if exact:
            return exact
        pool: dict[str, Track] = {}
        for track in self.by_title.get(title, []):
            pool[track.id] = track
        for track in self.by_artist.get(artist, []):
            pool[track.id] = track
        for token in set(title.split()[:3] + artist.split()[:2]):
            if len(token) >= 3:
                for track in self.by_token.get(token, [])[:80]:
                    pool[track.id] = track
        return list(pool.values())[:120]

    def match(self, source: SourceTrack, source_index: int = 0, min_score: float = CONFIRM_THRESHOLD) -> MatchResult:
        best: Track | None = None
        best_key = (0.0, 0)
        for track in self.candidates(source):
            dims = compare_track(source, track)
            # The surest level first; within it, the track that agrees on more.
            key = (match_level(dims), sum(1 for v in dims.values() if v is Agreement.AGREE))
            if key[0] and key > best_key:
                best, best_key = track, key
        matched_id = best.id if best and best_key[0] >= min_score else None
        confidence = best_key[0] if matched_id else 0.0
        return MatchResult(
            source_index=source_index,
            source=source,
            confidence=confidence,
            matched_track_id=matched_id,
            auto_accept=bool(matched_id and confidence >= AUTO_ACCEPT_THRESHOLD),
            needs_confirmation=bool(matched_id and confidence < AUTO_ACCEPT_THRESHOLD),
        )


def match_sources_to_library(
    sources: list[SourceTrack],
    library_tracks: Iterable[Track],
    *,
    exclude_podcasts: bool = True,
    min_score: float = CONFIRM_THRESHOLD,
) -> list[MatchResult]:
    matcher = LibraryMatcher(library_tracks, exclude_podcasts=exclude_podcasts)
    return [matcher.match(source, index, min_score) for index, source in enumerate(sources)]


def migration_stats(results: list[MatchResult]) -> dict:
    total = len(results)
    matched = sum(1 for result in results if result.matched_track_id)
    auto = sum(1 for result in results if result.auto_accept)
    pending = sum(1 for result in results if result.needs_confirmation)
    unmatched = total - matched
    return {
        "total": total,
        "matched": matched,
        "auto_accept": auto,
        "needs_confirmation": pending,
        "unmatched": unmatched,
        "matched_ratio": round(matched / total, 5) if total else 1.0,
    }
