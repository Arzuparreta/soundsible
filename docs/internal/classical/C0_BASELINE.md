# C0 Measurement Corpus Baseline

- **Generated:** `2026-12-07T01:10:18.227535+00:00`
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
| Track -> work precision | 100.00% (8/8) | Conflicting Op./Hob./ordinal numbers rejected |
| Track -> work recall | 100.00% (8/8) | Covers composer-prefixed & unprefixed titles |
| Movement index accuracy | 100.00% | Exact movement position extraction |
| YTM whole-release matching | 100.00% (3/3) | Order-independent Hungarian assignment + abstention |
| Reissue merging | 1 recording from 2 editions | Kleiber DG ISRC overlap merged; compilation/excerpt flagged (`True` / `True`) |
| Q3 title localization coverage | 50/50 ES, 50/50 original | Fallback chain: app -> English -> original |

## Album matching ground-truth cases

| Case | Expected | Matched | Confidence | Coverage | Max Delta | Reason |
| --- | --- | --- | ---: | ---: | ---: | --- |
| Kleiber DG Beethoven 5 (remastered timing delta) | True | True | 0.991 | 100.00% | 0.013 | `matched_all_movements` |
| Saariaho / Nagano (reordered tracks on YouTube Music) | True | True | 0.999 | 100.00% | 0.003 | `matched_all_movements` |
| Wrong performance / duration mismatch (abstain) | False | False | 0.262 | 25.00% | 0.037 | `insufficient_evidence` |
