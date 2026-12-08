# C0 Measurement Corpus Baseline

- **Generated:** `2026-12-08T15:09:17.517977+00:00`
- **Mode:** `fixture` (run `PYTHONPATH=. .venv/bin/python scripts/classic_corpus_eval.py --mode fixture`)
- **Corpus size:** 50 works across all 8 required genres (`True`)

## Corpus genre distribution

| Genre | Works |
| --- | ---: |
| `symphony` | 8 |
| `concerto` | 8 |
| `chamber` | 7 |
| `solo_keyboard` | 8 |
| `mass` | 8 |
| `opera` | 4 |
| `lied` | 3 |
| `contemporary` | 4 |

## Metrics

| Measurement | Result | Notes |
| --- | --- | --- |
| Track -> work precision | 100.00% (22/22) | Tracks named as a work that are that work, against the whole seeded catalogue |
| Track -> work recall | 100.00% (22/22) | Tracks with a work that are named as it; 3 tracks correctly left unnamed |
| Movement index accuracy | 100.00% | Movement of the correctly named tracks |
| YTM whole-release matching | 100.00% (4/4) | Each release track paired with the one upload that is it; never on running time alone |
| Reissue merging | 1 recording from 2 editions | Kleiber DG ISRC overlap merged; compilation/excerpt flagged (`True` / `True`) |
| Q3 title localization coverage | 50/50 ES, 50/50 original | Fallback chain: app -> English -> original |

## Album matching ground-truth cases

| Case | Expected | Matched | Tracks paired | Reason |
| --- | --- | --- | ---: | --- |
| Kleiber DG Beethoven 5 (remastered timing delta) | True | True | 4 | `matched_all_movements` |
| Saariaho / Nagano (reordered tracks on YouTube Music) | True | True | 5 | `matched_all_movements` |
| Wrong performance / duration mismatch (abstain) | False | False | 0 | `no_pairs` |
| Compilation whose running times fit another work (no pairs) | False | False | 0 | `no_pairs` |
