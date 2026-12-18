# Upstream sync status

- Upstream repo: https://github.com/webrecorder/py-wacz
- Synced to: v0.6.0 (6627200)
- Last audit/impl date: 2026-12-18
- WACZ spec pin: 1.1.1 (unchanged; see F2 watch below)

## Correction to the 2026-09-02 audit: PR #43 `--copy-pages` was NOT ported

The previous version of this file claimed PR #43 / v0.5.0 (`--copy-pages`)
was "already ported" because the flag existed in
`Sources/wacz/CreateCommand.swift`. That was wrong in substance: the flag
was plumbed into `WACZCreatorOptions.copyPages` but `WACZCreator.create`
never read it. Custom pages were always deserialized and re-serialized
(unknown fields dropped, header regenerated), and `--extra-pages` was
copied as-is unconditionally. This was a base gap inside v0.5.0 itself,
fixed in the 2026-12-18 pass below (finding F1 in the audit).

## F1 `--copy-pages` (implemented 2026-12-18)

Upstream semantics (`wacz/main.py` create flow,
`validate_pages_jsonl_file` in `wacz/util.py`) now mirrored in
`Sources/WACZSwift/WACZCreator.swift` and
`Sources/WACZSwift/Pages/PageSerializer.swift`
(internal `validatePagesJSONL(data:filename:)`; `WACZCreator` reads the
file `Data` once and both validates and copies those same bytes):

- `copyPages=true` with `--pages`: the file is validated first (filename
  must end in `.jsonl`; line 1 JSON object needs `format`+`id`; later
  lines need `url`+`ts`). Invalid input aborts creation by throwing
  `WACZError.invalidPagesFile` before any output file is created.
  Validation runs before any existing output is removed, so a
  pre-existing file at `options.output` is left untouched on abort
  (safer — no data loss; test-locked). Valid input is copied byte-as-is
  to `pages/pages.jsonl` — no deserialize/re-serialize, so unknown
  fields (`loadState`, `status`, `seed`, `favIconUrl`, ...) survive.
  Copy-pages output with valid `--pages` (+ `--extra-pages`) passes
  `WACZValidator().validate(at:)` (round-trip test-locked). Datapackage
  parity: upstream `generate_datapackage` (`wacz/waczindexer.py:343`)
  hashes every ZIP entry (the copied pages entry included — it is
  written before datapackage generation) and takes `title` from
  `res.title`/recording metadata (`waczindexer.py:158,366`) and
  `mainPageURL` from `res.url` (`waczindexer.py:35,374`) — never from
  `pages[0]`. Swift step 7 does the same (options fields only; re-reads
  the archive and hashes each entry), so no `pages[0]`-derived metadata
  is lost under copy-pages on either side.
- `copyPages=true` with `--extra-pages`: copied byte-as-is to
  `pages/extraPages.jsonl` when valid; when invalid it is ignored with
  the upstream warning `Ignoring invalid extraPages.jsonl file` and
  creation continues.
- Matched-generation suppression: under `copyPages=true` no generated
  page lists are written (no detected/passed re-serialization, no
  split-seeds extra list), mirroring upstream's `not res.copy_pages`
  generation guards. With `copyPages=true` and no `--pages`, no
  `pages/pages.jsonl` entry is generated at all.
- Decision (pre-merge review MUST-FIX 2, option (a) — upstream parity):
  `--copy-pages` without `--pages` creates a pageless archive upstream
  (copy block gated on `res.pages != None`, `wacz/main.py:182`;
  generation blocks gated on `not res.copy_pages`, `wacz/main.py:301,315,346,358`;
  flow continues to datapackage, `wacz/main.py:371` — no error, no
  fallback to detection). Swift keeps this parity behavior, prints
  `Warning: --copy-pages without --pages: no pages file copied; archive
  will fail validation` at create time, and the archive fails
  `WACZValidator` with `Missing required file: pages/pages.jsonl`
  (test-locked). Upstream prints no warning in this combination; the
  Swift warning is the only divergence.
- `--split-seeds` / `--extract-text` combined with `--copy-pages` are
  dropped; Swift prints a warning for each at create time (upstream is
  silent — Swift-added divergence). Honest scope note: the step-4
  `!options.copyPages` split-seeds guard in `WACZCreator.create` is not
  load-bearing under copy paths, because `pages == []` there (copied
  bytes bypass the page list entirely); no test claims coverage of it.
- `copyPages=false` (default): unchanged — custom pages are
  deserialized and re-serialized, `--extra-pages` is copied as-is.

Notes: copied entries use Swift's DEFLATE entry compression (extracted
bytes are byte-identical; compression method is not part of the
copy-as-is contract). An unreadable `--extra-pages` file counts as
invalid and is ignored+warned (upstream raises instead; Swift fails
closed). An empty `.jsonl` file is valid, as upstream (its line loop
never runs). The extension check lowercases the filename, as upstream
does (`filename.lower().endswith(".jsonl")`, `wacz/util.py:115`), so
`.JSONL`/`.Jsonl` are accepted (test-locked). Wrong-extension path:
upstream's validator returns false silently (`wacz/util.py:115-116`)
and its callers print the reason (`Unable to create WACZ without valid
pages.jsonl file, quitting`, `wacz/main.py:187`; `Ignoring invalid
extraPages.jsonl file`, `wacz/main.py:222`); Swift's validator prints
`File <name> is invalid JSONL` and `WACZCreator` prints/throws the same
caller-level reasons. Embedder caveat: the `WACZSwift` library has no
logging/progress mechanism (only the CLI layer in `Sources/wacz`
prints), so `create()` copy/ignore/warning messages go to stdout —
upstream parity, but embedders get no quiet mode. Error case: invalid
`--pages` under `--copy-pages` throws the dedicated
`WACZError.invalidPagesFile` (trivial+safe: the only exhaustive switch
is its own `description`), so callers can tell bad input from archive
errors; page-deserialize failures still throw `invalidWACZ`.

Tests (`Tests/WACZSwiftTests/WACZCreatorTests.swift`, mirroring upstream
`tests/test_optional_flags_wacz.py`): valid copy-pages byte fidelity for
pages+extra (unknown fields survive) plus `WACZValidator` round-trip
(`isValid == true`), invalid pages abort with no archive written
(malformed `.jsonl` and `.txt`; pre-existing output untouched), invalid
extra ignored with creation succeeding (`.txt`, malformed, non-object
`[1,2]` line, non-UTF-8 bytes, missing-`ts` line), default path pinned
byte-exactly to `serialize(deserialize(input).pages, hasText: false)`,
copy-pages-without-pages suppression with validator failure
(`Missing required file: pages/pages.jsonl`), and validator key-check
pins (incl. `PAGES.JSONL`).

## #48 missing-pages error text (decision 2026-12-18)

Upstream commit 6627200 changed the validator message for a missing
`pages/pages.jsonl` to "A pages file is missing from your pages folder;
you must have a pages.jsonl in your pages folder". Decision: **keep the
Swift string** `Missing required file: pages/pages.jsonl`
(`Sources/WACZSwift/WACZValidator.swift`) — precision (exact path named)
over verbatim upstream parity. No code change in this pass; the
validator lock-in test asserts the Swift string, and no test asserts the
upstream verbatim text. Validation pass/fail semantics were already
identical on both sides.

## v0.5.0..6627200 range dispositions (2026-12-18 audit)

- R1 importlib instead of pkg_resources (#54): NOT-APPLICABLE. Python-only
  dependency swap; Swift version strings are hardcoded constants.
- R2 packaging/deps/CI/release group (pyproject.toml, authsign pins,
  PyPI publish rework, `0.6.0` release): NOT-APPLICABLE. SwiftPM is the
  analogue of pyproject; signing wire protocol unchanged upstream, Swift
  talks to an external signing URL and never links authsign. (Local
  authsign verifier fallback remains the separate F3 watch.)
- R3 correct UTC datetime (#57): ALREADY-BACKPORTED by construction —
  every Swift `DateFormatter` pins UTC. Lock-in test added:
  `createdFormatPin` in `TimestampTests.swift`.
- R4 avoid importing `requests` without the signing extra:
  NOT-APPLICABLE. No third-party HTTP dependency; URLSession is stdlib
  and signing is only attempted when configured.
- R5 validate reports errors for every task (#62): ALREADY-BACKPORTED in
  intent — `WACZValidator` accumulates errors across all checks and the
  CLI prints every error. Lock-in test added: `accumulateAllErrors` in
  `WACZValidatorTests.swift`. (Frictionless schema validation itself is
  the separate F3 watch.)
- R6 missing-pages message (#48): see decision above — Swift text kept.

## Carried from the 2026-09-02 audit (v0.4.8..v0.5.0)

- PR #35 hashtag matching: NOT-APPLICABLE (unchanged rationale — Swift
  has no dict-matching step between custom pages and WARC URLs).
- v0.4.8 `--log-directory`: already ported (unchanged).
- Wording correction: the `typer`/`authsign` dependency pins sit inside
  the PR #43 commit itself, not in separate remaining commits. The
  remaining v0.4.8..v0.5.0 commits are README/doc typo fixes.
  Not-applicable-to-Swift conclusion unchanged.

## Open watches (no action taken)

- F2 — WACZ spec 1.2.0 exists as a draft (`profile`/`home` changes,
  `wacz_version`/`mainPageUrl` removal) but upstream py-wacz code still
  pins spec 1.1.1 and `latest` still resolves to 1.1.1. Swift spec pin
  stays 1.1.1. Revisit only if spec `/latest/` or py-wacz moves.
- F3 — Frictionless-schema validation parity and local authsign verifier
  fallback: pre-existing initial-port divergences, absent on both the
  v0.6.0 range and this pass. Pursue only on owner request.

## Swift-only divergences preserved

1. Plain-text `indexes/index.cdx` written DEFLATE (not upstream
   gzipped `index.cdx.gz` STORE) for wabac.js discoverability.
2. Bare CDX filename with no `archive/` prefix (wabac.js prepends it).
3. `CZlibWACZ` target name (avoids clash when embedded alongside other
   packages' `CZlib`).
4. Public `WARCRecord` initializer for external `WARCWriter` users.
5. `WARCWriter` and warc-swift support types (per-record gzip writing).
6. Documented initial-port deltas (SwiftSoup text extraction vs
   boilerpy3; structural validation vs frictionless; Sendable structs).
7. Accumulate-all-errors validator returning structured `[String]`
   errors (see R5).
8. Independent versioning (`WACZSwift 0.1.0` / CLI `0.1.0` vs py-wacz
   `0.6.0`); spec pin 1.1.1 on both sides.

Verification (F1 pass + pre-merge fix pass, 2026-12-18): `swift test` —
52 tests in 9 suites passed.
