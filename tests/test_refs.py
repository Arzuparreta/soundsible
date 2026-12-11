"""The Ref encoding every channel uses (`shared/refs.py`)."""

import pytest

from shared import refs
from shared.collection.refs import file_ref, item_id_from_ref, item_ref, storage_id_from_ref
from shared.refs import Ref, opaque, unpack


def test_a_ref_round_trips_through_its_text():
    ref = Ref.parse("playlist:9f86d081884c7d65")
    assert (ref.kind, ref.id) == ("playlist", "9f86d081884c7d65")
    assert str(ref) == "playlist:9f86d081884c7d65"
    assert Ref.parse(str(ref)) == ref


@pytest.mark.parametrize("text", [
    None, 3, "", "playlist", "playlist:", ":abc", "nope:abc",
    "item:has space", "item:a/b", "item:a:b", "item:café", "item:" + "a" * 2049,
])
def test_anything_else_is_not_a_ref(text):
    with pytest.raises(ValueError):
        Ref.parse(text)


def test_every_base_kind_is_known():
    for kind in refs.BASE_KINDS:
        assert str(Ref(kind, "x")) == f"{kind}:x"


@pytest.mark.parametrize("ident", ["ordinary-recording", "Old : cinéma", "~reserved"])
def test_storage_refs_preserve_legacy_ids(ident):
    assert item_id_from_ref(item_ref(ident).id) == ident
    assert storage_id_from_ref("file", file_ref(ident).id) == ident


def test_a_product_adds_its_own_kinds_once(monkeypatch):
    monkeypatch.setattr(refs, "_kinds", dict(refs._kinds))
    refs.register_kinds("test-product", "test_kind")
    refs.register_kinds("test-product", "test_kind")
    assert "test_kind" in refs.kinds()
    with pytest.raises(ValueError, match="already belongs"):
        refs.register_kinds("another-product", "test_kind")
    with pytest.raises(ValueError, match="already belongs"):
        refs.register_kinds("test-product", "playlist")
    with pytest.raises(ValueError, match="Invalid"):
        refs.register_kinds("test-product", "Bad-Kind")


def test_classic_registers_its_kinds():
    from shared.classic import register_classic_component
    register_classic_component()
    for kind in ("composer", "work", "recording", "performer"):
        assert Ref(kind, "x").kind == kind


def test_an_opaque_id_is_deterministic_path_safe_and_reversible():
    token = opaque(1, "5432", "Ludovico Einaudi / Ólafur", "https://feed.example/ep?id=7&x=y")
    assert token == opaque(1, "5432", "Ludovico Einaudi / Ólafur", "https://feed.example/ep?id=7&x=y")
    assert str(Ref("episode", token)).startswith("episode:")
    assert unpack(token) == [1, "5432", "Ludovico Einaudi / Ólafur", "https://feed.example/ep?id=7&x=y"]


@pytest.mark.parametrize("token", ["", "!!!", "bm90IGpzb24", "eyJhIjoxfQ"])
def test_unpack_refuses_what_opaque_did_not_make(token):
    with pytest.raises(ValueError):
        unpack(token)


def test_an_opaque_id_that_would_not_fit_a_ref_is_refused():
    with pytest.raises(ValueError):
        opaque("x" * 1600)
