"""Tests for DJ seed resolution, catalog identity normalisation, and library recovery."""

from __future__ import annotations

from types import SimpleNamespace
from unittest.mock import MagicMock, patch

from shared.main.dj import planning as dj_planning
from shared.main.listening import music_candidates
from shared.collection.models import LibraryMetadata, Track


def _mock_api(tracks: list[Track], favourites: set[str] | None = None) -> dict:
    library = SimpleNamespace(metadata=LibraryMetadata(version=1, tracks=tracks, playlists={}, settings={}))
    return {
        "get_library": MagicMock(return_value=library),
        "user_id": "user-1",
        "get_downloader": MagicMock(),
        "queue_manager_dl": MagicMock(),
        "start_downloader_pump": MagicMock(),
        "parse_intake_item": MagicMock(),
        "favourite_library_ids": MagicMock(return_value=set(favourites or ())),
        "emit_to_user": MagicMock(),
    }


def _track(
    track_id: str,
    title: str,
    artist: str,
    *,
    youtube_id: str | None = None,
    media_kind: str | None = None,
    duration: int = 210,
) -> Track:
    return Track(
        id=track_id,
        title=title,
        artist=artist,
        album="Album",
        duration=duration,
        file_hash=f"hash-{track_id}",
        original_filename=f"{track_id}.mp3",
        file_size=1024,
        bitrate=320,
        format="mp3",
        local_path=f"/music/{track_id}.mp3",
        youtube_id=youtube_id,
        media_kind=media_kind,
    )


def test_music_set_item_keeps_catalog_source_as_preview_not_fake_library_track():
    item = dj_planning.music_set_item(
        {
            "id": "catalog_track:opaque-ref",
            "source": "catalog",
            "youtube_id": "dQw4w9WgXcQ",
            "title": "Never Gonna Give You Up",
            "artist": "Rick Astley",
            "duration": 213,
        },
        source_id="src-1",
        label="Search",
    )
    assert item is not None
    assert item["track_id"] is None
    assert item["source"] == "preview"
    assert item["source_pool"] == "related"
    assert item["youtube_id"] == "dQw4w9WgXcQ"
    assert item["id"] == "dQw4w9WgXcQ"


def test_catalog_seed_without_youtube_id_resolves_anchor_and_walks_related_graph():
    api = _mock_api([])
    related_rows = [
        {"id": "next0000001", "title": "Follow Up", "channel": "Artist", "duration": 200},
        {"id": "next0000002", "title": "Second Song", "channel": "Other", "duration": 220},
    ]
    catalog_seed = {
        "id": "catalog_track:recording-1",
        "source": "catalog",
        "title": "Rare Track",
        "artist": "Rare Artist",
        "duration": 205,
    }
    with (
        patch.object(music_candidates, "engine_api", return_value=api),
        patch.object(
            music_candidates.catalog_resolution,
            "resolve_candidates",
            return_value=({"id": "seed0000001"}, []),
        ) as resolve_mock,
        patch.object(
            music_candidates.related_work,
            "cached_many",
            return_value={"seed0000001": related_rows},
        ),
    ):
        body, status = dj_planning.build_music_set_route(
            {
                "session_id": "cat-seed",
                "seed": catalog_seed,
                "sources": [{"id": "s1", "label": "Rare Track", "tracks": [catalog_seed]}],
                "limit": 4,
            },
            schedule=False,
        )

    assert status == 200
    assert resolve_mock.called
    assert {item["id"] for item in body["items"]} == {"next0000001", "next0000002"}
    assert body["empty_reason"] is None


def test_local_track_without_youtube_id_resolves_anchor_in_context_related():
    local = _track("local-1", "Imported Song", "Indie Artist", youtube_id=None)
    api = _mock_api([local])
    related_rows = [{"id": "rel00000001", "title": "Neighbour", "channel": "Peer", "duration": 190}]
    with (
        patch.object(music_candidates, "engine_api", return_value=api),
        patch.object(
            music_candidates.catalog_resolution,
            "resolve_candidates",
            return_value=({"id": "yt000000001"}, []),
        ) as resolve_mock,
        patch.object(
            music_candidates.related_work,
            "cached_many",
            return_value={"yt000000001": related_rows},
        ),
    ):
        walk = music_candidates.context_related(
            api["get_library"]().metadata,
            [{"id": "local-1", "track_id": "local-1", "title": "Imported Song", "artist": "Indie Artist"}],
            personalise=False,
        )

    assert resolve_mock.called
    assert not walk.warming
    assert [item["id"] for item in walk.items] == ["rel00000001"]


def test_dj_plan_v6_recovers_from_library_when_related_graph_is_empty():
    seed_track = _track("t-seed", "Current Song", "Daft Punk")
    same_artist = _track("t-same", "Another Song", "Daft Punk")
    fav_track = _track("t-fav", "Favourite Song", "Justice")
    other_track = _track("t-other", "Other Song", "Air")
    podcast = _track("t-pod", "Episode 1", "Host", media_kind="podcast_episode")
    api = _mock_api([seed_track, same_artist, fav_track, other_track, podcast], favourites={"t-fav"})
    seed_ref = {"id": "t-seed", "track_id": "t-seed", "title": "Current Song", "artist": "Daft Punk"}

    with (
        patch.object(music_candidates, "engine_api", return_value=api),
        patch.object(
            music_candidates,
            "context_related",
            return_value=music_candidates.GraphWalk([], False, False),
        ),
    ):
        body, status = dj_planning.build_music_set_route(
            {
                "session_id": "recovery-1",
                "seed": seed_ref,
                "sources": [{"id": "s1", "label": "Current Song", "tracks": [seed_ref]}],
                "limit": 4,
            },
            schedule=False,
        )

    assert status == 200
    assert body["empty_reason"] is None
    ids = [item["id"] for item in body["items"]]
    assert "t-seed" not in ids
    assert "t-pod" not in ids
    assert set(ids) == {"t-same", "t-fav", "t-other"}
    assert ids[0] == "t-same"


def test_dj_plan_v6_does_not_bypass_warming_with_library_recovery():
    seed_track = _track("t-seed", "Current Song", "Daft Punk")
    backup_track = _track("t-backup", "Backup Song", "Daft Punk")
    api = _mock_api([seed_track, backup_track])
    seed_ref = {"id": "t-seed", "track_id": "t-seed", "title": "Current Song", "artist": "Daft Punk"}

    with (
        patch.object(music_candidates, "engine_api", return_value=api),
        patch.object(
            music_candidates,
            "context_related",
            return_value=music_candidates.GraphWalk([], True, True),
        ),
    ):
        body, status = dj_planning.build_music_set_route(
            {
                "session_id": "warming-1",
                "seed": seed_ref,
                "sources": [{"id": "s1", "label": "Current Song", "tracks": [seed_ref]}],
                "limit": 4,
            },
            schedule=False,
        )

    assert status == 200
    assert body["items"] == []
    assert body["warming"] is True
    assert body["empty_reason"] == "temporary_failure"


def test_dj_plan_v6_accepts_seed_without_sources_list():
    seed_track = _track("t-seed", "Current Song", "Artist A")
    backup_track = _track("t-next", "Backup Song", "Artist B")
    api = _mock_api([seed_track, backup_track])
    seed_ref = {"id": "t-seed", "track_id": "t-seed", "title": "Current Song", "artist": "Artist A"}

    with (
        patch.object(music_candidates, "engine_api", return_value=api),
        patch.object(
            music_candidates,
            "context_related",
            return_value=music_candidates.GraphWalk([], False, False),
        ),
    ):
        body, status = dj_planning.build_music_set_route(
            {"session_id": "seed-only", "seed": seed_ref, "sources": [], "limit": 4},
            schedule=False,
        )

    assert status == 200
    assert [item["id"] for item in body["items"]] == ["t-next"]


def test_dj_plan_v6_respects_explicit_refill_exhaustion_unless_recovery_requested():
    first = _track("t-1", "First", "Artist A")
    second = _track("t-2", "Second", "Artist A")
    outside = _track("t-outside", "Outside", "Artist B")
    api = _mock_api([first, second, outside])
    payload = {
        "session_id": "explicit-refill",
        "segment_index": 1,
        "source_policy": "explicit",
        "seed": {"id": "t-2", "track_id": "t-2", "title": "Second", "artist": "Artist A"},
        "sources": [{
            "id": "pcm",
            "label": "PCM",
            "activation": 0,
            "tracks": [
                {"id": "t-1", "track_id": "t-1", "title": "First", "artist": "Artist A"},
                {"id": "t-2", "track_id": "t-2", "title": "Second", "artist": "Artist A"},
            ],
        }],
        "exclude": ["t-1", "t-2"],
        "limit": 4,
    }

    with (
        patch.object(music_candidates, "engine_api", return_value=api),
        patch.object(
            music_candidates,
            "context_related",
            return_value=music_candidates.GraphWalk([], False, False),
        ),
    ):
        body, status = dj_planning.build_music_set_route(payload, schedule=False)
        recovered_body, recovered_status = dj_planning.build_music_set_route(
            {**payload, "recovery": True},
            schedule=False,
        )

    assert status == 200
    assert body["items"] == []
    assert body["empty_reason"] == "exhausted"
    assert recovered_status == 200
    assert [item["id"] for item in recovered_body["items"]] == ["t-outside"]


def test_dj_plan_v6_does_not_recover_from_library_on_degraded_walk():
    seed_track = _track("t-seed", "Current Song", "Daft Punk")
    backup_track = _track("t-backup", "Backup Song", "Daft Punk")
    api = _mock_api([seed_track, backup_track])
    seed_ref = {"id": "t-seed", "track_id": "t-seed", "title": "Current Song", "artist": "Daft Punk"}

    with (
        patch.object(music_candidates, "engine_api", return_value=api),
        patch.object(
            music_candidates,
            "context_related",
            return_value=music_candidates.GraphWalk([], degraded=True, warming=False),
        ),
    ):
        body, status = dj_planning.build_music_set_route(
            {
                "session_id": "degraded-1",
                "seed": seed_ref,
                "sources": [{"id": "s1", "label": "Current Song", "tracks": [seed_ref]}],
                "limit": 4,
            },
            schedule=False,
        )

    assert status == 200
    assert body["items"] == []
    assert body["degraded"] is True
    assert body["warming"] is False
    assert body["empty_reason"] == "temporary_failure"


def test_legacy_dj_route_recovers_from_library_when_base_plan_is_empty():
    seed_track = _track("t-seed", "Current Song", "Artist A")
    backup_track = _track("t-backup", "Backup Song", "Artist A")
    podcast = _track("t-pod", "Episode", "Host", media_kind="podcast_episode")
    api = _mock_api([seed_track, backup_track, podcast])
    empty_base = {
        "v": 1,
        "plan_id": "p1",
        "intent": "auto_mode",
        "profile": "balanced",
        "seed_identity": "t-seed",
        "items": [],
        "degraded": False,
        "pool_counts": {"local": 0, "related": 0, "discovery": 0},
        "generated_at": 1,
    }

    with patch.object(music_candidates, "engine_api", return_value=api):
        body, status = dj_planning.build_legacy_route(
            {
                "seed": {"id": "t-seed", "track_id": "t-seed", "title": "Current Song", "artist": "Artist A"},
                "limit": 4,
            },
            build_plan=lambda _: (empty_base, 200),
            artist_candidates=lambda *_: [],
            schedule=False,
        )

    assert status == 200
    assert [item["id"] for item in body["items"]] == ["t-backup"]


def test_legacy_dj_route_does_not_recover_when_base_plan_is_degraded():
    seed_track = _track("t-seed", "Current Song", "Artist A")
    backup_track = _track("t-backup", "Backup Song", "Artist A")
    api = _mock_api([seed_track, backup_track])
    degraded_base = {
        "v": 1,
        "plan_id": "p1",
        "intent": "auto_mode",
        "profile": "balanced",
        "seed_identity": "t-seed",
        "items": [],
        "degraded": True,
        "pool_counts": {"local": 0, "related": 0, "discovery": 0},
        "generated_at": 1,
    }

    with patch.object(music_candidates, "engine_api", return_value=api):
        body, status = dj_planning.build_legacy_route(
            {
                "seed": {"id": "t-seed", "track_id": "t-seed", "title": "Current Song", "artist": "Artist A"},
                "limit": 4,
            },
            build_plan=lambda _: (degraded_base, 200),
            artist_candidates=lambda *_: [],
            schedule=False,
        )

    assert status == 200
    assert body["items"] == []
    assert body["degraded"] is True


def test_anchor_resolve_exception_marks_walk_degraded_and_skips_library_recovery():
    seed_track = _track("local-1", "Imported Song", "Indie Artist", youtube_id=None)
    backup_track = _track("t-backup", "Backup Song", "Indie Artist")
    api = _mock_api([seed_track, backup_track])
    seed_ref = {"id": "local-1", "track_id": "local-1", "title": "Imported Song", "artist": "Indie Artist"}

    with (
        patch.object(music_candidates, "engine_api", return_value=api),
        patch.object(
            music_candidates.catalog_resolution,
            "resolve_candidates",
            side_effect=RuntimeError("provider unavailable"),
        ),
    ):
        body, status = dj_planning.build_music_set_route(
            {
                "session_id": "resolve-error-1",
                "seed": seed_ref,
                "sources": [{"id": "s1", "label": "Imported Song", "tracks": [seed_ref]}],
                "limit": 4,
            },
            schedule=False,
        )

    assert status == 200
    assert body["items"] == []
    assert body["degraded"] is True
    assert body["empty_reason"] == "temporary_failure"
