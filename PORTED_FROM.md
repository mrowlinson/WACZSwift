# Upstream sync status

- Upstream repo: https://github.com/webrecorder/py-wacz
- Synced to: v0.5.0
- Last audit date: 2026-09-02

## Audit notes (2026-09-02)

Compared py-wacz v0.4.8 -> v0.5.0 (5 commits) against WACZSwift:

- PR #35 / v0.4.9 ("ignore hashtag when matching pages to URLs in WARCs"):
  **Not applicable.** Upstream's fix strips the URL fragment inside
  `construct_passed_pages_dict` (wacz/util.py) so a custom pages list can be
  matched against WARC-record URLs via `check_http_and_https` in
  `WACZIndexer.check_pages_and_text` (wacz/waczindexer.py). WACZSwift has no
  equivalent matching step: `WACZCreator.create` (Sources/WACZSwift/WACZCreator.swift)
  either loads `customPages` verbatim and uses them as-is, or detects pages
  directly from the WARC via `PageDetector.detectPages` — it never reconciles
  a user-supplied page list against WARC-record URLs by dictionary lookup, so
  there is no fragment-mismatch bug to fix here.
- PR #43 / v0.5.0 (`--copy-pages`): already ported (`copy-pages` flag in
  `Sources/wacz/CreateCommand.swift`).
- v0.4.8 `--log-directory`: already ported (`logDirectory` in
  `Sources/WACZSwift/WACZCreator.swift`).
- Remaining commits in the v0.4.8..v0.5.0 range are README/doc typo fixes and
  a Python dependency pin bump (`typer`, `authsign`) — not applicable to a
  Swift port.

No code changes made this pass.
