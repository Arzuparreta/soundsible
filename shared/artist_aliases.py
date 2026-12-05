"""Reviewed links between provider artist records.

Each group needs independent attribution. Spelling, fan counts and proximity
in search results can suggest a link but cannot establish it.
"""

# The official discography lists both El Círculo (credited by Deezer to 346661)
# and Camisa de Fuerza (credited to 318620741): https://www.kaseoreal.com/musica
# The similarly named 69276732 profile is outside this attribution.
_DEEZER_GROUPS = (("346661", "318620741"),)
_DEEZER_PRIMARY = {provider_id: group[0] for group in _DEEZER_GROUPS for provider_id in group}
_DEEZER_MEMBERS = {group[0]: group for group in _DEEZER_GROUPS}


def primary_deezer_artist(artist_id: str) -> str:
    return _DEEZER_PRIMARY.get(artist_id, artist_id)


def deezer_artist_members(artist_id: str) -> tuple[str, ...]:
    primary = primary_deezer_artist(artist_id)
    return _DEEZER_MEMBERS.get(primary, (primary,))
