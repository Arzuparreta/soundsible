"""Query-only YouTube provider operations shared by downloader and Pages."""

from shared.memo import Memo

_peek_memo: Memo[dict | None] = Memo(ttl_sec=60, maxsize=256)


def search(get_downloader, query: str, *, limit: int, use_ytmusic: bool, enrich: bool) -> list[dict]:
    downloader = get_downloader(open_browser=False).downloader
    return downloader.search_youtube(
        query, max_results=limit, use_ytmusic=use_ytmusic, enrich_missing=enrich,
    )


def peek(get_downloader, target: str, cache_key: str) -> dict | None:
    def fetch():
        downloader = get_downloader(open_browser=False).downloader
        row = downloader.peek_brief(target)
        if row:
            video_id = str(row.get("id") or "").strip()
            if video_id and video_id != cache_key:
                _peek_memo.put(video_id, row)
        return row

    return _peek_memo.resolve(cache_key, fetch)
