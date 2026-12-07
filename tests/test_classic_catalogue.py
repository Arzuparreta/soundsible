"""Tests for Soundsible Classic SQLite catalogue, Q3 titles, MB & Open Opus ingestion, and traces."""

from __future__ import annotations

from shared.classic import catalogue, traces


def test_lazy_catalogue_creation_seed_and_q3_titles(isolated_runtime):
    db_file = catalogue.catalogue_db_path()
    assert not db_file.exists()

    store = catalogue.get_catalogue_store()
    # Simply obtaining the store wrapper still hasn't touched SQLite.
    assert not db_file.exists()

    composers = store.list_composers(limit=60)
    assert db_file.is_file()
    assert len(composers) >= 35

    works_es = store.list_works(lang="es", prefer_original=False, limit=60)
    assert works_es
    # Check Q3: localized Spanish vs fallback English vs original
    b5_es = store.get_work("work:beethoven-symphony-5", lang="es", prefer_original=False)
    assert b5_es is not None
    assert "Quinta" in b5_es["display_title"] or "Sinfonía" in b5_es["display_title"]
    b5_orig = store.get_work("work:beethoven-symphony-5", lang="es", prefer_original=True)
    assert b5_orig is not None
    assert b5_orig["display_title"] == b5_orig["title_original"]

    # Fallback: German fallback -> English -> Original
    sample = {
        "title": "Fallback Title",
        "title_original": "Orig Title",
        "titles": {"en": "Fallback Title", "orig": "Orig Title"},
    }
    assert catalogue.select_work_title(sample, lang="pt", prefer_original=False)["display_title"] == "Fallback Title"
    assert catalogue.select_work_title({"title_original": "Всенощное бдение"}, lang="fr")["display_title"] == "Всенощное бдение"

    store.close()


def test_search_catalogue_with_catalogue_numbers_nicknames_and_keys(isolated_runtime):
    store = catalogue.get_catalogue_store()

    res_cat = store.search_catalogue("Op. 67", lang="en")
    assert any(w["id"] == "work:beethoven-symphony-5" for w in res_cat["works"])

    res_nick = store.search_catalogue("Claro de luna", lang="es")
    assert any(w["id"] == "work:beethoven-sonata-14-moonlight" for w in res_nick["works"])

    res_comp = store.search_catalogue("Zelenka")
    assert any(c["id"] == "composer:zelenka" for c in res_comp["composers"])
    store.close()


def test_musicbrainz_work_tree_and_openopus_hydration_with_mocks(isolated_runtime, monkeypatch):
    store = catalogue.get_catalogue_store()
    mb_work_id = "12345678-1234-1234-1234-1234567890ab"
    mb_comp_id = "abcdefab-1234-1234-1234-abcdefabcdef"

    monkeypatch.setattr(
        "shared.providers.musicbrainz.search_works",
        lambda q, limit=10: [{"id": mb_work_id, "title": "All-Night Vigil, Op. 37"}],
    )
    monkeypatch.setattr(
        "shared.providers.musicbrainz.get_work",
        lambda mbid: {
            "id": mb_work_id,
            "title": "Всенощное бдение, op. 37",
            "aliases": [{"locale": "en", "name": "All-Night Vigil, Op. 37"}, {"locale": "es", "name": "Vigilia nocturna, Op. 37"}],
            "attributes": [{"type": "Key", "value": "C major"}],
            "relations": [
                {"target-type": "artist", "type": "composer", "artist": {"id": mb_comp_id, "name": "Sergei Rachmaninoff"}},
                {"target-type": "work", "type": "parts", "direction": "forward", "ordering-key": 2, "work": {"id": "p2", "title": "Благослови, душе моя"}},
                {"target-type": "work", "type": "parts", "direction": "forward", "ordering-key": 1, "work": {"id": "p1", "title": "Приидите, поклонимся"}},
            ],
        },
    )
    monkeypatch.setattr(
        "shared.providers.wikidata.lookup_composer_portrait_and_description",
        lambda mbid, lang="en": {"portrait_url": "https://example.invalid/rach.jpg", "description": "Russian composer"},
    )

    search_res = store.search_catalogue("Всенощное", lang="es", live_musicbrainz=True)
    assert any(w["mbid"] == mb_work_id for w in search_res["works"])

    ingested = store.get_work(mb_work_id, lang="es", prefer_original=False)
    assert ingested is not None
    assert ingested["display_title"] == "Vigilia nocturna, Op. 37"
    assert [m["position"] for m in ingested["movements"]] == [1, 2]

    comp_enriched = store.get_composer(f"mb:{mb_comp_id}", enrich_wikidata=True)
    assert comp_enriched is not None
    assert comp_enriched["portrait_url"] == "https://example.invalid/rach.jpg"

    monkeypatch.setattr(
        "shared.providers.openopus.fetch_dump",
        lambda: {
            "composers": [
                {
                    "id": "999",
                    "complete_name": "Franz Schubert",
                    "name": "Schubert",
                    "birth": "1797-01-31",
                    "death": "1828-11-19",
                    "epoch": "Romantic",
                    "popular": "1",
                    "recommended": "1",
                    "works": [{"id": "777", "title": "Winterreise, D. 911", "genre": "Vocal", "popular": "1", "recommended": "1"}],
                }
            ]
        },
    )
    counts = store.hydrate_openopus()
    assert counts == {"composers": 1, "works": 1}

    # Trace persistence in both JSONL and SQLite
    tr = traces.record_trace(
        kind="catalogue_search",
        work_id=ingested["id"],
        sources_tried=["musicbrainz:work"],
        candidates=[{"id": ingested["id"], "score": 1.0}],
        outcome="found",
        reason="MB ingest test",
        catalogue=store,
    )
    listed = store.list_traces(work_id=ingested["id"])
    assert len(listed) == 1
    assert listed[0]["trace_id"] == tr["trace_id"]
    assert store.get_trace(tr["trace_id"]) is not None
    assert (isolated_runtime.log_dir / "classic-resolution.jsonl").is_file()
    store.close()
