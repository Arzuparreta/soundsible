"""Tests for whole-release YouTube Music matching (C8, C45), abstention, and all 6 Q2 choices."""

from __future__ import annotations

from shared.classic import catalogue, resolver
from shared.classic.identification import WorkIdentifier
from shared.classic.corpus import FIXTURE_ALBUM_MATCH_CASES


def test_album_matching_fixtures(isolated_runtime):
    store = catalogue.get_catalogue_store()
    identifier = WorkIdentifier(store)
    results = {}
    for case in FIXTURE_ALBUM_MATCH_CASES:
        work = store.get_work(case["work_id"])
        res = resolver.match_release_to_ytmusic_album(
            case["release_tracks"], case["yt_album"], work=work, identifier=identifier,
        )
        assert res["matched"] is case["expected_matched"], f"{case['name']}: {res}"
        if "expected_pairs" in case:
            assert res["paired"] == case["expected_pairs"], f"{case['name']}: {res}"
        results[case["name"]] = res

    # Reordered uploads: each act goes to the upload that is it.
    saariaho = results[FIXTURE_ALBUM_MATCH_CASES[1]["name"]]
    assert {a["movement_position"]: a["video_id"] for a in saariaho["assignments"]} == {
        1: "ytSaariaho01",
        2: "ytSaariaho02",
        3: "ytSaariaho03",
        4: "ytSaariaho04",
        5: "ytSaariaho05",
    }
    store.close()


def test_running_time_alone_never_pairs_an_upload(isolated_runtime):
    """Same durations, but the uploads name another work or say nothing at all."""
    store = catalogue.get_catalogue_store()
    work = store.get_work("work:beethoven-symphony-5")
    release = [
        {"title": "Symphony No. 5: I. Allegro con brio", "duration": 439, "movement_position": 1},
        {"title": "Symphony No. 5: II. Andante con moto", "duration": 594, "movement_position": 2},
    ]
    album = {"id": "x", "title": "Relaxing Classics", "tracks": [
        {"id": "a", "title": "Moonlight Sonata", "duration": 439},
        {"id": "b", "title": "Track 2", "duration": 594},
    ]}
    res = resolver.match_release_to_ytmusic_album(release, album, work=work, identifier=WorkIdentifier(store))
    assert res["paired"] == 0 and not res["partial"]
    store.close()


def _sample_work_and_recording(store):
    work = store.get_work("work:beethoven-symphony-5", lang="en")
    assert work is not None
    rec = {
        "id": "rec:kleiber-5",
        "work_id": work["id"],
        "performers": [{"id": "perf:kleiber", "name": "Carlos Kleiber", "role": "conductor"}],
        "performers_summary": "Carlos Kleiber",
        "year": 1975,
        "label": "DG",
        "completeness": "complete",
        "primary_release": {
            "id": "rel-1",
            "title": "Beethoven: Symphonies Nos. 5 & 7",
            "label": "DG",
            "year": 1975,
            "completeness": "complete",
            "tracks": [
                {"deezer_id": "1", "title": "Symphony No. 5: I. Allegro con brio", "duration": 439, "movement_position": 1},
                {"deezer_id": "2", "title": "Symphony No. 5: II. Andante con moto", "duration": 594, "movement_position": 2},
                {"deezer_id": "3", "title": "Symphony No. 5: III. Scherzo", "duration": 308, "movement_position": 3},
                {"deezer_id": "4", "title": "Symphony No. 5: IV. Allegro", "duration": 660, "movement_position": 4},
            ],
        },
        "releases": [
            {
                "id": "rel-1",
                "title": "Bad Mastering Press",
                "label": "Label A",
                "year": 1975,
                "completeness": "complete",
                "tracks": [
                    {"deezer_id": "1", "title": "Symphony No. 5: I. Allegro con brio", "duration": 439, "movement_position": 1},
                    {"deezer_id": "2", "title": "Symphony No. 5: II. Andante con moto", "duration": 594, "movement_position": 2},
                    {"deezer_id": "3", "title": "Symphony No. 5: III. Scherzo", "duration": 308, "movement_position": 3},
                    {"deezer_id": "4", "title": "Symphony No. 5: IV. Allegro", "duration": 660, "movement_position": 4},
                ],
            },
            {
                "id": "rel-2",
                "title": "DG Original Source Remaster",
                "label": "DG",
                "year": 2023,
                "completeness": "complete",
                "tracks": [
                    {"deezer_id": "11", "title": "Symphony No. 5: I. Allegro con brio", "duration": 439, "movement_position": 1},
                    {"deezer_id": "12", "title": "Symphony No. 5: II. Andante con moto", "duration": 594, "movement_position": 2},
                    {"deezer_id": "13", "title": "Symphony No. 5: III. Scherzo", "duration": 308, "movement_position": 3},
                    {"deezer_id": "14", "title": "Symphony No. 5: IV. Allegro", "duration": 660, "movement_position": 4},
                ],
            },
        ],
    }
    return work, rec


def test_resolve_recording_automatic_alternate_release_and_cache(isolated_runtime, monkeypatch):
    store = catalogue.get_catalogue_store()
    work, rec = _sample_work_and_recording(store)

    monkeypatch.setattr(
        "shared.classic.resolver.search_ytmusic_albums",
        lambda query, cookies=None, max_results=5: (
            [{"id": "MPREb_good", "title": "DG Original Source Remaster"}] if "DG Original Source" in query else []
        ),
    )
    monkeypatch.setattr(
        "shared.classic.resolver.extract_ytmusic_album",
        lambda bid, cookies=None: {
            "id": bid,
            "title": "DG Original Source Remaster",
            "tracks": [
                {"id": "vidBeeth001", "title": "Symphony No. 5: I. Allegro con brio", "duration": 440, "position": 1},
                {"id": "vidBeeth002", "title": "Symphony No. 5: II. Andante con moto", "duration": 596, "position": 2},
                {"id": "vidBeeth003", "title": "Symphony No. 5: III. Scherzo", "duration": 308, "position": 3},
                {"id": "vidBeeth004", "title": "Symphony No. 5: IV. Allegro", "duration": 661, "position": 4},
            ],
        },
    )

    res = resolver.resolve_recording(work, rec, catalogue=store)
    assert res["status"] == "playable"
    assert res["source_kind"] == "alternate_release"
    assert res["matched_release"]["id"] == "rel-2"
    assert [m["video_id"] for m in res["movements"]] == [
        "vidBeeth001",
        "vidBeeth002",
        "vidBeeth003",
        "vidBeeth004",
    ]
    # Movement III carries attacca_next -> Movement IV
    assert res["movements"][2]["attacca_next"] is True
    # Cached hit returns immediately
    cached = resolver.resolve_recording(work, rec, catalogue=store)
    assert cached["cached"] is True
    store.close()


def test_abstention_offers_all_six_q2_choices_and_executes_explicit_choices(isolated_runtime, monkeypatch):
    store = catalogue.get_catalogue_store()
    work, rec = _sample_work_and_recording(store)
    other_rec = {
        **rec,
        "id": "rec:karajan-5",
        "performers": [{"id": "perf:karajan", "name": "Herbert von Karajan", "role": "conductor"}],
        "performers_summary": "Herbert von Karajan",
    }
    store.set_cached_interpretations(work["id"], {"work_id": work["id"], "recordings": [rec, other_rec]})

    # Primary & alternate fail -> abstains explicitly with all 6 choices.
    monkeypatch.setattr("shared.classic.resolver.search_ytmusic_albums", lambda *a, **kw: [])
    res = resolver.resolve_recording(work, rec, catalogue=store)
    assert res["status"] == "unresolved"
    assert [c["number"] for c in res["choices"]] == [1, 2, 3, 4, 5, 6]

    # Choice 4: whole_work_video (two-step: candidates -> explicit selection)
    monkeypatch.setattr(
        "shared.classic.resolver.search_whole_work_videos",
        lambda q, cookies=None, max_results=8: [
            {"id": "vidWhole111", "title": "Beethoven 5 Kleiber Complete", "channel": "Archive", "duration": 2005}
        ],
    )
    step1 = resolver.apply_q2_choice(work, rec, choice="whole_work_video", catalogue=store)
    assert step1["status"] == "needs_selection"
    assert "Different source" in step1["source_warning"]

    step2 = resolver.apply_q2_choice(
        work,
        rec,
        choice="whole_work_video",
        payload={"video_id": "vidWhole111", "title": "Beethoven 5 Kleiber Complete", "duration": 2005},
        catalogue=store,
    )
    assert step2["status"] == "playable"
    assert step2["movements"][0]["verified"] is False

    # Choice 5: movement_by_movement carries mixed-performance warning
    # Each movement is the upload that names this work and this movement; the
    # performer's upload is preferred over another of the same movement.
    def movement_search(artist, title, cookies=None, max_results=6):
        movement = title.split(": ", 1)[1]
        number = movement.split(".")[0]
        return [
            {"id": f"vidOther{number}".ljust(11, "x")[:11], "title": f"Beethoven: Symphony No. 5 - {movement}", "channel": "Somebody", "duration": 400},
            {"id": f"vidKleib{number}".ljust(11, "x")[:11], "title": f"Beethoven: Symphony No. 5 - {movement} (Carlos Kleiber)", "channel": "Archive", "duration": 440},
            {"id": f"vidNinth{number}".ljust(11, "x")[:11], "title": f"Beethoven: Symphony No. 9 - {movement}", "channel": "Somebody", "duration": 440},
        ]

    monkeypatch.setattr("shared.classic.resolver.search_match_candidates", movement_search)
    mbm = resolver.apply_q2_choice(work, rec, choice="movement_by_movement", catalogue=store)
    assert mbm["status"] == "playable"
    assert mbm["mixed_performance_warning"] is True
    assert all(m["verified"] is True for m in mbm["movements"])
    assert all(m["video_id"].startswith("vidKleib") for m in mbm["movements"])

    # Choice 6: unavailable
    unavail = resolver.apply_q2_choice(work, rec, choice="unavailable", catalogue=store)
    assert unavail["status"] == "unavailable"

    # Traces recorded for every decision
    recorded = store.list_traces(recording_id=rec["id"], limit=20)
    assert any(t["kind"] == "q2_choice_taken" for t in recorded)
    store.close()
