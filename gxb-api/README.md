# Humanizer through the GXB API

The specification of the Humanizer service for the GXB API (`api.gxb.vc`, `mcp.gxb.vc`). Written 2026-11-30.

Status: specified and tested here. Not deployed. Where it runs is a proposal (section 6) that waits for the API manager.

## 1. Source of truth

**humanizer-rb, this repository** (github.com/gxbvc/humanizer-rb, `main`), at 0.2.0 (3048478, 2026-10-22) plus the report layer in this change.

- It is the `humanizer` our agents run (gem 0.2.0, the same `patterns.rb` as this repo).
- A local clone of a third-party Node project (github.com/brandonwise/humanizer 2.2.0) also exists on the same machine. It is not ours and is not used.
- Publication state, checked 2026-11-30 on rubygems.org: only **0.1.0** (2026-03-16) is published. 0.2.0 was built (`humanizer-rb-0.2.0.gem` in this repo) and installed locally from that file, but never pushed. The task to publish 0.2.0 is still open in fact. The service pins the gem by git revision, so it does not wait for RubyGems.

## 2. Operations

Every operation is a pure computation on the text the caller sends: nothing is stored, sent, charged or logged. No model and no provider is called.

| Operation | HTTP | Same as the CLI | Answer `data` |
|---|---|---|---|
| `humanizer.score_report.get` | `POST /score_report` | `humanizer analyze --json` (`--verbose`, `--patterns`); `score` is `humanizer score` | score 0 to 100, `pattern_score`, `uniformity_score`, `total_matches`, `word_count`, `stats`, `categories`, `findings` (pattern, weight, matches with line, column and suggestion), `summary` |
| `humanizer.suggestion_report.get` | `POST /suggestion_report` | `humanizer suggest --json` | the scores, `critical` / `important` / `minor` suggestions, `guidance`, `style_tips` |
| `humanizer.text_stats.get` | `POST /text_stats` | `humanizer stats --json` | word, sentence and paragraph counts, burstiness, type-token ratio, trigram repetition, Flesch-Kincaid, sentence lengths |
| `humanizer.autofix.get` | `POST /autofix` | the `autofix` part of `humanizer humanize --autofix --json` | `text` (the fixed text) and `fixes` (what changed) |
| `humanizer.pattern.list` | `GET /patterns` | (the detector table) | the 32 detectors: id, name, category, weight, description |

Arguments (flat, contract 3.4): `text` (required, 1 to 200,000 characters, UTF-8). `score_report` also takes `pattern_ids` (1 to 32 detector ids) and `verbose` (every match, instead of the first 5 per detector).

`meta` on every answer: `engine: "humanizer-rb"`, `engine_version`, `pattern_count`. The gateway adds its own fields (contract 4.2).

The manifest is `gxb-api/openapi.json`, made by `ruby -Ilib gxb-api/manifest.rb > gxb-api/openapi.json` from the gem's own tables. A test fails when the file and the code differ.

### Why "get" on POST, and not "rewrite.create"

The text can be long and is often private (client emails, drafts). It must not go into a query string, where access and proxy logs keep it. So each text operation is a `get` on `POST` with `x-gxb.body_read: true` (service contract 2.3, added for this service in gxb/api 3b366a7). The gateway decides the token scope by effects, so these calls get a `read` token, and the service accepts a `read` token on exactly these routes.

The tool really does rewrite, but only mechanically (`--autofix`: fixed phrase swaps, straight quotes, chatbot openers and closers). It changes nothing anywhere and gives the same answer for the same text, so it is a read (`humanizer.autofix.get`), not a `rewrite.create`. A model-written rewrite would be a different operation: `paid` (model cost), `idempotency.key: required`, and a `cost` declaration. It is not part of this tool and is not specified here.

## 3. Contract declarations (3.3, 3.7)

| Field | Value | Why |
|---|---|---|
| `effects` | `[]` | Reads only. |
| `body_read` | `true` on the four POST operations | Section 2. |
| `action` | `get`, and `list` for patterns | Strict CRUD. |
| `idempotent` | `true` | Same text and options, same answer (tested). |
| `authz` | `target: "caller"` (gets), `collection: "caller"` (patterns) | There is no stored record; the report belongs to the caller's own call. |
| `cost` | none | No model, no provider. CPU only (section 5). |
| `idempotency` | none | Not allowed with no effects (3.7). |
| `approval` | `none`, written out | Nothing to approve. |
| `artifacts`, `job` | none | No files; every call ends in about 1.5 s at most. |
| `lifecycle` | `beta` | Until it runs in production. |

Checks run on 2026-11-30 against gxb/api 3b366a7:
- `cargo test --test contract check_manifest_file` with this manifest: 5 operations, none left out, all `scope=read`.
- The conformance gate (`gate.py`, with the 3.7 rules) on a catalog export of this manifest: 0 errors, 0 warnings for `humanizer`.

## 4. Errors

| Status | `error.code` | When |
|---|---|---|
| 422 | `text_required` | `text` missing or not a string |
| 422 | `text_empty` | only spaces |
| 422 | `text_not_utf8` | not valid UTF-8 |
| 422 | `text_too_long` | more than 200,000 characters |
| 422 | `pattern_ids_invalid` | not a list of known detector ids |
| 401, 403, 503 | | token rules (contract 2.4) |

`error.details.field` names the argument. The message never repeats the text. Note: the CLI silently drops unknown `--patterns` ids; the service refuses them. That is the only intended difference.

## 5. Parity with the real CLI

`test/gxb_api_test.rb`, on the fixed texts in `test/fixtures/parity/` (chatbot-heavy, plain note, markdown report with emoji, curly quotes and dashes, the three 0.2.0 psycholinguistic detectors, a long human essay, one line):

- For every text, each report from `Humanizer::Report` (what the service answers as `data`) equals the JSON of the real CLI (`bin/humanizer`): `analyze --json` with and without `--verbose` and `--patterns`, `score --json`, `suggest --json`, `stats --json`, `humanize --autofix --json`. Whole documents, not samples.
- The same reports equal the `humanizer` installed on PATH (gem 0.2.0 as people run it today). The installed version printed `stats` as a Ruby inspect string in `--json` (a bug, fixed in this change), so for it `stats` alone is left out of the comparison.
- The CLI's scores are pinned (70, 2, 85, 70, 52, 1, 54). A detector change moves them on purpose.
- Each answer is checked against the schemas declared in the manifest, and the reports are deterministic.

Speed on this Mac: 200,000 characters take about 0.6 s (human text) to 1.4 s (AI-heavy text, all matches). The largest answer seen is about 2.5 MB of JSON (a 200,000-character AI-heavy text with every match), under the 10 MB answer limit.

## 6. Where it runs (proposal; not built)

| Option | What | For | Against |
|---|---|---|---|
| **A. A small service of its own (recommended)** | `humanizer.gxb.vc`: a Rack app of about 200 lines (no Rails, no database), this gem pinned by git revision. Routes: `/openapi.json` (this file), `/gxb/access`, the five operations. Token check by Auth introspection (contract 2.1, with the 60 s cache), read token allowed only on the `body_read` routes. One log line per request, never the body. | The same code as the CLI, so parity is by construction. Stateless: no data to back up or protect at rest. | One more app to deploy and patch. Needs an Auth audience, an exchange row and an introspection caller (Auth manager), a deploy entry and DNS, and the `services.yaml` line. |
| B. Inside the API (Rust) | A built-in operation, with the detectors ported to Rust. | No extra app. | Two implementations of 32 detectors to keep equal; the gateway today only dispatches to registered services. |
| C. Inside an existing Ruby app | Routes in Sites, Mailer or Tasks. | No new deploy. | Couples an unrelated app's releases, tokens and audience to this tool. |

`/gxb/access` (proposal): `eligible: true` for every active person Auth knows, with `class: internal` at first; `public` later if GXB wants it for clients.

Before anything is built: the API manager's OK on option A, then Auth (audience `https://api.humanizer.gxb.vc`, exchange row for `gxb-api`, introspection caller) and the deploy.

## 7. Things found in the CLI (not changed here)

- Three different score bands: the badge uses 25/50/75, the label 19/44/69 and the summary 20/45/70. Callers should read the number, not a band.
- `analyze` counts words with one tokenizer (`word_count` 84 on fixture 01) and `stats` with another (83).
- Autofix runs the opener rules in order, so "Certainly! Here is a comprehensive overview ..." loses "Certainly!" but keeps "Here is a comprehensive overview ...".

Fixed here: `--json` of `analyze`, `humanize` and `suggest` printed `stats` as a Ruby inspect string; it is now an object, the same as `stats --json`.
