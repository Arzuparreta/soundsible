"""A recommendation sent in Pages can be acted on by Commands."""

import uuid

import pytest

from shared.api import app
from shared.commands import receipts
from shared.identity.hardening import _rate_limiter
from shared.identity.multiuser_migration import ensure_multiuser_layout
from shared.identity.user_context import user_context
from shared.main.listening import discovery_feed, discovery_intelligence


@pytest.mark.parametrize("action, field, multiplier", [
    ("not_interested", "feedback_ref", lambda: discovery_intelligence.recommendation_multiplier("music:deezer:300")),
    ("less_from_artist", "feedback_artist_ref",
     lambda: discovery_intelligence.artist_recommendation_multiplier(deezer_artist_id="42")),
])
def test_feedback_on_a_page_card_reaches_the_shared_ranker_and_can_be_undone(monkeypatch, action, field, multiplier):
    account = ensure_multiuser_layout()["user_id"]
    _rate_limiter._events.clear()
    client = app.test_client()
    item = {
        "id": "deezer:300", "title": "Song", "artist": "Artist", "source": "deezer",
        "deezer_id": "300", "external_ids": {"deezer_id": "300", "deezer_artist_id": "42"},
        "recommendation_identity": "music:deezer:300",
    }
    monkeypatch.setattr(discovery_feed, "read_feed", lambda _limit, **_kwargs: ({
        "items": [item], "sections": [{"id": "songs", "title_key": "songs", "item_ids": [item["id"]]}],
    }, 200))

    def command(verb, ref):
        response = client.post(f"/api/v1/commands/{verb}", json={"ref": ref},
                               headers={receipts.HEADER: uuid.uuid4().hex})
        assert response.status_code == 200, response.get_json()
        return response.get_json()

    assert client.get("/api/discovery/music/feed").get_json()["items"] == [item]
    response = client.get("/api/v1/pages/discover")
    assert response.status_code == 200, response.get_json()
    card, = response.get_json()["sections"][0]["cards"]
    assert action in card["actions"] and card[field] != card["ref"]

    result = command(action, card[field])
    with user_context(account):
        assert multiplier() < 1
    assert command("undo_discovery_feedback", result["undo_ref"])["status"] == "done"
    with user_context(account):
        assert multiplier() == 1
