import feedparser
import pytest

from shared.main.podcasts import rss as podcast_rss
from shared.main.podcasts.rss import check_feed, fetch_feed_body, parse_feed, parse_feed_episodes, parse_feed_image


def _feed(channel_extra: str = "", items: str = "") -> bytes:
    return f"""<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0"
     xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"
     xmlns:media="http://search.yahoo.com/mrss/">
  <channel>
    <title>My Show</title>
    {channel_extra}
    {items}
  </channel>
</rss>
""".encode()


def _item(guid: str, extra: str = "") -> str:
    return f"""
    <item>
      <title>Episode {guid}</title>
      <guid>{guid}</guid>
      <enclosure url="https://cdn.example.com/{guid}.mp3" type="audio/mpeg" length="1" />
      {extra}
    </item>
    """


SHOW_ART = '<itunes:image href="https://cdn.example.com/show.jpg" />'


def test_episode_without_art_inherits_the_show_cover():
    episodes = parse_feed_episodes(_feed(SHOW_ART, _item("ep1")), "https://example.com/rss")
    assert [e["image"] for e in episodes] == ["https://cdn.example.com/show.jpg"]


def test_episode_art_wins_over_the_show_cover():
    xml = _feed(SHOW_ART, _item("ep1", '<itunes:image href="https://cdn.example.com/ep1.jpg" />'))
    episodes = parse_feed_episodes(xml, "https://example.com/rss")
    assert [e["image"] for e in episodes] == ["https://cdn.example.com/ep1.jpg"]


def test_media_thumbnail_counts_as_episode_art():
    xml = _feed(SHOW_ART, _item("ep1", '<media:thumbnail url="https://cdn.example.com/thumb.jpg" />'))
    episodes = parse_feed_episodes(xml, "https://example.com/rss")
    assert [e["image"] for e in episodes] == ["https://cdn.example.com/thumb.jpg"]


def test_relative_artwork_resolves_against_the_feed_url():
    xml = _feed('<itunes:image href="/art/show.png" />', _item("ep1"))
    episodes = parse_feed_episodes(xml, "https://example.com/feeds/rss.xml")
    assert [e["image"] for e in episodes] == ["https://example.com/art/show.png"]


def test_unsafe_artwork_is_dropped_rather_than_handed_to_the_downloader():
    # The Station fetches this URL when the episode is downloaded, so a feed
    # cannot use its artwork to point the engine at the loopback interface.
    xml = _feed(
        '<itunes:image href="http://127.0.0.1:8080/admin.png" />',
        _item("ep1", '<itunes:image href="javascript:alert(1)" />'),
    )
    episodes = parse_feed_episodes(xml, "https://example.com/rss")
    assert [e["image"] for e in episodes] == [""]


def test_titles_escaped_twice_by_the_publisher_read_as_plain_text():
    # esRadio puts `&quot;` inside CDATA, so feedparser hands it over literally.
    xml = _feed(
        "<itunes:author><![CDATA[Ra&amp;dio]]></itunes:author>",
        _item("ep1").replace(
            "<title>Episode ep1</title>",
            "<title><![CDATA[Entrevista: &quot;El censo&quot;]]></title>",
        ),
    )
    show, episodes = parse_feed(xml, "https://example.com/rss")
    assert show["author"] == "Ra&dio"
    assert [e["title"] for e in episodes] == ['Entrevista: "El censo"']


def test_show_cover_reads_itunes_and_plain_rss_images():
    itunes_only = feedparser.parse(_feed(SHOW_ART)).feed
    assert parse_feed_image(itunes_only) == "https://cdn.example.com/show.jpg"

    rss_only = feedparser.parse(
        _feed("<image><url>https://cdn.example.com/rss.jpg</url><title>My Show</title>"
              "<link>https://example.com</link></image>")
    ).feed
    assert parse_feed_image(rss_only) == "https://cdn.example.com/rss.jpg"

    assert parse_feed_image(feedparser.parse(_feed()).feed) == ""
    assert parse_feed_image(None) == ""


def test_one_parse_yields_the_show_and_its_episodes():
    xml = _feed(SHOW_ART + "<itunes:author>Host Name</itunes:author>", _item("ep1") + _item("ep2"))
    show, episodes = parse_feed(xml, "https://example.com/rss")
    assert show == {"title": "My Show", "author": "Host Name", "image_url": "https://cdn.example.com/show.jpg"}
    assert [e["guid"] for e in episodes] == ["ep1", "ep2"]
    assert episodes == parse_feed_episodes(xml, "https://example.com/rss")


def test_show_without_an_author_is_credited_to_its_subtitle():
    # The same fallback a subscription records, so a show opened from the
    # directory reads the same before and after it is followed.
    show, _ = parse_feed(_feed("<itunes:subtitle>A weekly show</itunes:subtitle>"), "https://example.com/rss")
    assert show["author"] == "A weekly show"
    show, _ = parse_feed(_feed(), "https://example.com/rss")
    assert show == {"title": "My Show", "author": "", "image_url": ""}


class _Stream:
    """A response that hands its body over a few bytes at a time and counts
    what was taken, so a test can see the read stop."""

    def __init__(self, body: bytes, chunk: int = 64):
        self.chunks = [body[i:i + chunk] for i in range(0, len(body), chunk)]
        self.taken = 0
        self.closed = False

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.closed = True

    def raise_for_status(self):
        pass

    def iter_content(self, chunk_size):
        for chunk in self.chunks:
            self.taken += 1
            yield chunk


def _serve(monkeypatch, body: bytes, limit: int) -> _Stream:
    stream = _Stream(body)
    monkeypatch.setattr(podcast_rss, "_MAX_FEED_BYTES", limit)
    monkeypatch.setattr(podcast_rss.requests, "get", lambda *args, **kwargs: stream)
    return stream


def _page(xml: bytes, ends_at: bytes, first: bytes = b"<item>") -> int:
    """A page size that runs out at `ends_at`. Pages are measured from the
    first entry; the feed's head comes with every one of them."""
    return xml.index(ends_at) - xml.index(first)


def _all_pages(url: str = "https://example.com/rss"):
    after, pages = 0, []
    while True:
        page = fetch_feed_body(url, after)
        pages.append(page)
        if page.next is None:
            return pages
        after = page.next


def test_a_feed_within_the_limit_is_read_whole(monkeypatch):
    xml = _feed(SHOW_ART, _item("ep1") + _item("ep2"))
    _serve(monkeypatch, xml, limit=len(xml))
    assert fetch_feed_body("https://example.com/rss") == (xml, None)


def test_a_feed_past_the_limit_opens_with_the_episodes_that_arrived_whole(monkeypatch):
    # #250: a decade-old show's feed ran past the limit and the show opened
    # with no episodes at all.
    xml = _feed(SHOW_ART, "".join(_item(f"ep{n}") for n in range(1, 6)))
    stream = _serve(monkeypatch, xml, limit=_page(xml, b"<guid>ep3</guid>"))

    page = fetch_feed_body("https://example.com/rss")

    assert page.next == 2
    # Closed into a whole document, so feedparser reads it once, strictly.
    assert not feedparser.parse(page.xml).bozo
    show, episodes = parse_feed(page.xml, "https://example.com/rss")
    assert show == {"title": "My Show", "author": "", "image_url": "https://cdn.example.com/show.jpg"}
    assert episodes == parse_feed_episodes(xml, "https://example.com/rss")[:2]
    # The rest of the feed is left on the server.
    assert stream.taken < len(stream.chunks)
    assert stream.closed


def test_each_page_picks_up_where_the_last_one_ended(monkeypatch):
    # An entry with no audio is no episode, but it is still passed over: the
    # count that says where a page starts is of entries.
    no_audio = "<item><title>Housekeeping</title><guid>note</guid></item>"
    items = [_item(f"ep{n}") for n in range(1, 8)]
    items.insert(2, no_audio)
    xml = _feed(SHOW_ART, "".join(items))
    _serve(monkeypatch, xml, limit=_page(xml, b"<guid>ep3</guid>"))

    pages = _all_pages()

    assert len(pages) > 2
    assert all(not feedparser.parse(page.xml).bozo for page in pages)
    episodes = [e for page in pages for e in parse_feed_episodes(page.xml, "https://example.com/rss")]
    assert episodes == parse_feed_episodes(xml, "https://example.com/rss")
    assert [parse_feed(page.xml, "https://example.com/rss")[0]["title"] for page in pages] == ["My Show"] * len(pages)


def test_a_page_past_the_end_of_the_feed_is_empty(monkeypatch):
    xml = _feed(SHOW_ART, "".join(_item(f"ep{n}") for n in range(1, 4)))
    _serve(monkeypatch, xml, limit=_page(xml, b"<guid>ep3</guid>"))

    page = fetch_feed_body("https://example.com/rss", after=10)

    assert page.next is None
    assert parse_feed_episodes(page.xml, "https://example.com/rss") == []


def test_a_feed_whose_first_episode_does_not_fit_is_refused(monkeypatch):
    xml = _feed(SHOW_ART, _item("ep1") + _item("ep2"))
    _serve(monkeypatch, xml, limit=_page(xml, b"</item>"))
    with pytest.raises(ValueError, match="Feed too large"):
        fetch_feed_body("https://example.com/rss")


def test_markup_quoted_in_show_notes_is_not_where_an_episode_ends(monkeypatch):
    notes = "<description><![CDATA[<p>Mailbag</p></item><item>]]></description>"
    xml = _feed(SHOW_ART, _item("ep1", notes) + _item("ep2", notes))
    # The limit falls just past the `</item>` quoted in the second episode.
    _serve(monkeypatch, xml, limit=xml.rindex(b"<item>]]>") - xml.index(b"<item>"))

    page = fetch_feed_body("https://example.com/rss")

    first_episode_ends = xml.index(b"</item>", xml.index(b"]]>")) + len(b"</item>")
    assert page.xml == xml[:first_episode_ends] + b"</channel></rss>"
    parsed = feedparser.parse(page.xml)
    assert not parsed.bozo
    assert [e.id for e in parsed.entries] == ["ep1"]


def test_an_rss_feed_is_cut_by_its_items_whatever_else_it_names_entry(monkeypatch):
    xml = _feed("<entry>Not an episode</entry>", "".join(_item(f"ep{n}") for n in range(1, 4)))
    _serve(monkeypatch, xml, limit=_page(xml, b"<guid>ep3</guid>"))

    page = fetch_feed_body("https://example.com/rss")

    assert [e["guid"] for e in parse_feed_episodes(page.xml, "https://example.com/rss")] == ["ep1", "ep2"]


ATOM = b"""<?xml version="1.0" encoding="utf-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <title>My Show</title>
  <entry><title>Episode 1</title><id>ep1</id>
    <link rel="enclosure" type="audio/mpeg" href="https://cdn.example.com/ep1.mp3"/></entry>
  <entry><title>Episode 2</title><id>ep2</id>
    <link rel="enclosure" type="audio/mpeg" href="https://cdn.example.com/ep2.mp3"/></entry>
  <entry><title>Episode 3</title><id>ep3</id>
    <link rel="enclosure" type="audio/mpeg" href="https://cdn.example.com/ep3.mp3"/></entry>
</feed>
"""

# RSS 1.0 keeps its episodes beside the channel rather than inside it.
RDF = b"""<?xml version="1.0" encoding="utf-8"?>
<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns="http://purl.org/rss/1.0/">
  <channel rdf:about="https://example.com/"><title>My Show</title></channel>
  <item rdf:about="https://example.com/ep1"><title>Episode 1</title><link>https://example.com/ep1</link></item>
  <item rdf:about="https://example.com/ep2"><title>Episode 2</title><link>https://example.com/ep2</link></item>
  <item rdf:about="https://example.com/ep3"><title>Episode 3</title><link>https://example.com/ep3</link></item>
</rdf:RDF>
"""


@pytest.mark.parametrize("xml, first", [(ATOM, b"<entry>"), (RDF, b"<item ")], ids=["atom", "rss1"])
def test_every_feed_format_is_paged_by_its_own_entries(monkeypatch, xml, first):
    _serve(monkeypatch, xml, limit=_page(xml, b"Episode 3", first))

    pages = _all_pages()

    parsed = [feedparser.parse(page.xml) for page in pages]
    assert not any(p.bozo for p in parsed)
    assert [p.feed.title for p in parsed] == ["My Show", "My Show"]
    assert [[e.title for e in p.entries] for p in parsed] == [["Episode 1", "Episode 2"], ["Episode 3"]]


class _Answer(_Stream):
    def __init__(self, body: bytes, status: int = 200, headers=None):
        super().__init__(body)
        self.status_code = status
        self.headers = headers or {}


def _answer(monkeypatch, answer: _Answer) -> list:
    sent = []

    def get(url, headers, **kwargs):
        sent.append(headers)
        return answer

    monkeypatch.setattr(podcast_rss.requests, "get", get)
    return sent


def test_a_first_read_keeps_what_tells_the_next_one_whether_the_feed_changed(monkeypatch):
    xml = _feed(items=_item("ep1"))
    sent = _answer(monkeypatch, _Answer(xml, headers={"ETag": 'W/"v1"', "Last-Modified": "Wed, 30 Sep 2026 20:55:15 GMT"}))
    looked = check_feed("https://example.com/rss")
    assert "If-None-Match" not in sent[0] and "If-Modified-Since" not in sent[0]
    assert looked.page == (xml, None)
    assert looked.validators == {"etag": 'W/"v1"', "last_modified": "Wed, 30 Sep 2026 20:55:15 GMT"}


def test_an_unchanged_feed_is_not_downloaded_again(monkeypatch):
    answer = _Answer(b"", status=304)
    sent = _answer(monkeypatch, answer)
    kept = {"etag": 'W/"v1"', "last_modified": "Wed, 30 Sep 2026 20:55:15 GMT"}
    looked = check_feed("https://example.com/rss", kept)
    assert sent[0]["If-None-Match"] == 'W/"v1"'
    assert sent[0]["If-Modified-Since"] == "Wed, 30 Sep 2026 20:55:15 GMT"
    assert looked == (None, kept)
    assert answer.taken == 0


def test_a_changed_feed_comes_back_with_its_new_validators(monkeypatch):
    xml = _feed(items=_item("ep2") + _item("ep1"))
    _answer(monkeypatch, _Answer(xml, headers={"ETag": '"v2"'}))
    looked = check_feed("https://example.com/rss", {"etag": '"v1"'})
    assert looked.page == (xml, None)
    assert looked.validators == {"etag": '"v2"'}
