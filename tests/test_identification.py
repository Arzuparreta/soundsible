"""Tests for the shared identification decision and credited-name index."""

from __future__ import annotations

from types import SimpleNamespace

from shared.identification import (
    AMBIGUOUS,
    RESOLVED,
    UNRESOLVED,
    Agreement,
    Comparison,
    NameIndex,
    Person,
    Scale,
    compare_sets,
    credit_segments,
    decide,
    level,
    name_key,
    observation_from_deezer,
    observation_from_track,
)

A, C, U = Agreement.AGREE, Agreement.CONFLICT, Agreement.UNKNOWN


# Any one agreeing dimension names a candidate.
ANY = Scale(level("named", *({d} for d in ("composer", "ordinal", "form", "title", "catalogue", "key"))))


def test_a_conflict_removes_a_candidate_and_the_one_left_is_named():
    verdict = decide(
        [
            Comparison("guarnieri", {"composer": C, "ordinal": A, "form": A}),
            Comparison("shostakovich", {"composer": A, "ordinal": A, "form": A}),
        ],
        ANY,
    )
    assert verdict.status == RESOLVED and verdict.entity_id == "shostakovich"


def test_candidates_that_fit_equally_are_ambiguous_not_the_first_one():
    verdict = decide(
        [
            Comparison("guarnieri", {"ordinal": A, "form": A, "title": A}),
            Comparison("henze", {"ordinal": A, "form": A, "title": A}),
        ],
        ANY,
    )
    assert verdict.status == AMBIGUOUS
    assert set(verdict.front) == {"guarnieri", "henze"}


def test_a_candidate_whose_agreements_contain_anothers_is_chosen():
    verdict = decide(
        [
            Comparison("rachmaninoff", {"catalogue": A, "key": A, "ordinal": A, "form": A}),
            Comparison("guarnieri", {"catalogue": U, "key": U, "ordinal": A, "form": A}),
        ],
        ANY,
    )
    assert verdict.entity_id == "rachmaninoff"


def test_not_enough_to_name_one_and_duplicates_of_one_entity():
    weak = decide([Comparison("x", {"form": A})], Scale(level("named", {"ordinal"})))
    assert weak.status == UNRESOLVED and weak.reason == "not_enough_to_name_one"
    assert decide([Comparison("x", {"form": U})], ANY).status == UNRESOLVED

    duplicates = decide(
        [Comparison("b", {"catalogue": A}), Comparison("a", {"catalogue": A})],
        ANY,
        same_entity=lambda left, right: True,
        representative=lambda c: c.candidate_id,
    )
    assert duplicates.status == RESOLVED and duplicates.entity_id == "a"


# A library-matching scale: one ISRC or title and artist is the track; another
# album only means asking first.
LIBRARY = Scale(
    level("same", {"isrc"}, {"title", "artist"}, value=1.0),
    level("ask", {"title"}, {"artist"}, tolerates={"album"}, value=0.9),
)


def test_a_tolerated_conflict_lowers_the_level_instead_of_ruling_out():
    verdict = decide([Comparison("t", {"title": A, "artist": A, "album": C})], LIBRARY)
    assert verdict.resolved and verdict.level.name == "ask" and verdict.value == 0.9


def test_the_surest_level_sets_the_bar_for_every_candidate():
    """The track that agrees on everything wins; the other album is no longer a contender."""
    verdict = decide(
        [
            Comparison("compilation", {"title": A, "artist": A, "album": C}),
            Comparison("album", {"title": A, "artist": A, "album": A}),
        ],
        LIBRARY,
    )
    assert verdict.entity_id == "album" and verdict.level.name == "same"


def test_a_conflict_no_level_tolerates_rules_a_candidate_out():
    assert decide([Comparison("t", {"title": A, "artist": C})], LIBRARY).status == UNRESOLVED


def test_grade_is_the_surest_level_one_candidate_earns():
    assert LIBRARY.grade(Comparison("t", {"isrc": A})).name == "same"
    assert LIBRARY.grade(Comparison("t", {"artist": A})).name == "ask"
    assert LIBRARY.grade(Comparison("t", {"album": A})) is None


def test_compare_sets():
    assert compare_sets({1}, {1, 2}) is A
    assert compare_sets({3}, {1, 2}) is C
    assert compare_sets(set(), {1}) is U


def _composers() -> NameIndex:
    return NameIndex([
        Person("jsb", "Johann Sebastian Bach", "Bach"),
        Person("cpe", "Carl Philipp Emanuel Bach", "Bach, C.P.E."),
        Person("jcb", "Johann Christian Bach", "Bach, J.C."),
        Person("rach", "Sergei Rachmaninoff", "Rachmaninoff"),
        Person("shos", "Dmitri Shostakovich", "Shostakovich"),
        Person("beet", "Ludwig van Beethoven", "Beethoven"),
        Person("herbert", "Victor Herbert", "Herbert"),
        Person("schumann", "Robert Schumann", "Schumann"),
        Person("schuman", "William Schuman", "Schuman"),
        Person("guarnieri", "Camargo Guarnieri", "Camargo Guarnieri"),
        Person("rvw", "Ralph Vaughan Williams", "Vaughan Williams"),
    ])


def test_credit_segments_split_credits_but_not_catalogue_numbers():
    assert credit_segments("Shostakovich - Piano Concerto No. 2: II. Andante") == [
        "Shostakovich", "Piano Concerto No. 2", "II. Andante",
    ]
    assert credit_segments("Haydn: Trumpet Concerto, Hob. VIIe:1: II. Andante") == [
        "Haydn", "Trumpet Concerto, Hob. VIIe:1", "II. Andante",
    ]
    assert credit_segments("VIVALDI // 'Juditha triumphans, RV 644'") == ["VIVALDI", "Juditha triumphans, RV 644"]


def test_names_a_title_states():
    names = _composers()
    people, segments = names.stated("Piano Concerto No. 2 in C Minor, Op. 18 : Rachmaninoff: Piano Concerto No. 2: I. Moderato")
    assert people == {"rach"} and segments == {1}
    assert names.stated("Shostakovich - Piano Concerto No. 2")[0] == {"shos"}
    assert names.stated("Beethoven's Symphony No. 9 : Scherzo")[0] == {"beet"}
    assert names.stated("Johann Sebastian Bach Partita in C minor BWV 826")[0] == {"jsb"}
    # A surname inside a sentence is not a credit.
    assert names.stated("Variations on a theme by Beethoven")[0] == set()


def test_surnames_initials_and_transliterations():
    names = _composers()
    assert names.whole(("bach",)) == {"jsb", "cpe", "jcb"}
    assert names.credited("J.S. Bach") == {"jsb"}
    assert names.credited("Bach, JS") == {"jsb"}
    assert names.credited("C.P.E. Bach") == {"cpe"}
    # Initials nobody known has: someone else of that name, still a statement.
    assert names.credited("W.F. Bach") == {"unknown:bach"}
    assert names.credited("Sergei Rachmaninov") == {"rach"}
    assert name_key("tschaikowsky") == name_key("tchaikovsky")
    # Exact spellings keep two composers the key would merge apart.
    assert names.credited("Schuman") == {"schuman"}
    assert names.credited("Schumann") == {"schumann"}
    assert names.credited("Vaughan Williams") == {"rvw"}
    assert names.credited("Guarnieri") == {"guarnieri"}


def test_a_credit_must_be_a_whole_name():
    names = _composers()
    assert names.credited("Herbert von Karajan") == set()
    assert names.credited("imusiciki") == set()
    assert names.credited("Krystian Zimerman, Wiener Philharmoniker & Leonard Bernstein") == set()
    assert names.credited("Sergei Rachmaninov, Valery Gergiev") == {"rach"}


def test_observations_keep_credits_apart():
    track = SimpleNamespace(
        id="t1", title="Shostakovich - Piano Concerto No. 2: II. Andante", album="", artist="imusiciki",
        album_artist="", track_number=1, disc_number=None, duration=365, isrc="",
    )
    obs = observation_from_track(track, {"composer": "Dmitri Shostakovich", "movement_number": "2"})
    assert obs.artists == ("imusiciki",) and obs.composer == "Dmitri Shostakovich" and obs.movement_number == 2

    row = {"id": 7, "title": "I. Moderato", "artist": {"name": "Yuja Wang"}, "album": {"id": 1, "title": "Rach 2"}}
    album = {"title": "Rachmaninoff: Piano Concerto No. 2", "contributors": [{"name": "Sergei Rachmaninov"}]}
    obs = observation_from_deezer(row, album)
    assert obs.album_title == "Rachmaninoff: Piano Concerto No. 2"
    assert obs.artists == ("Yuja Wang",) and obs.contributors == ("Sergei Rachmaninov",)
