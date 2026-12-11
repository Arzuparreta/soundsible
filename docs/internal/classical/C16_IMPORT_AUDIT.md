# C16 Package Split Import Audit

Static AST import audit across `shared/`, `player/`, and `setup_tool/` run on branch `feat/soundsible-classic` (Python `ast` walk over every `.py` module in those three trees).

## Summary counts

| Package bucket | Modules | Description |
| --- | ---: | --- |
| `soundsible-base` | 184 | Core station runtime, auth, users, devices, remote, streaming, downloader pool, loudness, UI dist, component registry (`shared/components.py`), base API shell |
| `soundsible-main` | 58 | Regular Soundsible product (`shared/main/dj*`, `shared/discover*`, `shared/discovery*`, `shared/podcasts*`, `shared/catalog_*`, `shared/library_*`, `shared/lyrics*`, `shared/main/subsonic*`, and corresponding `shared/api/routes/*`) |
| `soundsible-classic` | 10 | Soundsible Classic product (`shared/classic/*`, mounted through `shared/components.py` registry) |

## Cross-boundary import edges (56 total)

- `soundsible-classic -> soundsible-main`: **0** direct module imports. Classic reads Soundsible's `user_db(uid).load_library_metadata()` strictly through the shared `soundsible-base` SQLite repository (`shared.db`) and `shared.collection.models` only during explicit user-triggered "Import from Soundsible" scans, and only when `library.db` already exists on disk.
- `soundsible-main -> soundsible-classic`: **0** imports anywhere in Python or `ui_web/src/`.
- `shared/api/__init__.py -> shared.classic`: **1** guarded registration call (`shared.classic.register_classic_component()`), active only when `components.is_component_enabled("soundsible-classic")` is true; Classic blueprints mount via `shared.components.mount_registered_blueprints`.
- `soundsible-base -> soundsible-main`: **55** remaining edges across base modules that currently import Soundsible-product helpers directly. Extracting `soundsible-main` into a separate installable wheel requires inverting or hook-registering those 55 edges first.

## Remaining `soundsible-base -> soundsible-main` edges by subsystem

- **API bootstrap (`shared/api/__init__.py`, `shared/api/errors.py`, `shared/api/library_*.py`, `shared/api/routes/{auth,auto_mode,downloader,migration,playback,scrobble}.py`)** — 22 edges importing `shared.library_*`, `shared.main.dj*`, `shared.discovery*`, `shared.podcasts`, `shared.main.subsonic.credentials`, and `shared.api.routes.*` blueprints directly instead of mounting them via `shared.components`.
- **Base DB / storage / audio (`shared/db/{catalog,library,lyrics,schema}.py`, `shared/collection/items.py`, `shared/media/audio_files.py`)** — 12 edges importing `shared.library_{catalog,changes,dates,fingerprint,lifecycle,repair,search,write}`, `shared.collection.library_json`, and `shared.main.lyrics`.
- **Downloader & preview cache (`shared/acquisition/download_pump.py`, `shared/acquisition/download_queue.py`, `shared/downloader/**`, `shared/media/preview_cache.py`)** — 7 edges importing `shared.collection.library_lifecycle`, `shared.collection.library_json`, `shared.collection.library_repair`, `shared.catalog_resolution`, `shared.main.listening.discovery_intelligence`, and `shared.main.dj.session`.
- **User / migration / player core (`shared/identity/users.py`, `shared/collection/user_cores.py`, `shared/collection/models.py`, `shared/main/migration/service.py`, `shared/music_{candidates,plan}.py`, `player/{favourites_manager,library,saved_entities}.py`)** — 14 edges importing `shared.library_{json,lifecycle,intake,dates,fingerprint}`, `shared.discovery_signals`, and `shared.main.listening.discovery_intelligence`.

## Next steps for physical wheel extraction (follow-up C16 work)

1. Route all `soundsible-main` Flask blueprints in `shared/api/__init__.py` through `shared.components.register_component` / `mount_registered_blueprints` (matching `soundsible-classic`).
2. Replace `shared.discovery_signals` and `shared.collection.library_lifecycle` direct calls inside `shared/db/`, `shared/identity/users.py`, and `shared/downloader/` with a lightweight event/hook dispatcher in `soundsible-base`.
3. Decouple `shared/main/dj.session` invalidation hooks from `shared/media/preview_cache.py` and `shared/api/routes/playback.py` behind optional component callbacks.
4. Package `soundsible-base`, `soundsible-main`, and `soundsible-classic` wheels in CI release builds with SHA-256 manifests (`shared/components.parse_component_manifest` / `verify_component_sha256`).
