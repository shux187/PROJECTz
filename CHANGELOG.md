# Changelog

All notable changes to Node.js Event Processing API are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org/). Release tags are `p16-vX.Y.Z`.

## [1.0.0] - 2026-11-07

### Added

- An HTTP API on `node:http`, with no runtime dependencies: events, streaming NDJSON batches, the log, rules, metrics and health checks.
- CloudEvents 1.0.2 validation, with events stored exactly as sent, so large numbers aren't rounded.
- A durable, ordered log in SQLite, with duplicates recognised by source and ID.
- Threshold rules with fixed windows, conditions and grouping by subject, processed on a supervised worker thread, with each event counted once.
- A server-sent event stream that replays from any position, resumes after a reconnection, and drops a reader that stops reading.
- RFC 9457 errors, structured logs with request IDs, Prometheus metrics, and a clean shutdown.
- Tests that kill the real process mid-traffic.
- A record of the main decisions and their sources in `docs/decisions.md`.
- Project scaffold: community files, CI and CodeQL workflows.
