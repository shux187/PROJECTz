# Node.js Event Processing API

> P16 · part of the [shux187/PROJECTz](https://github.com/shux187/PROJECTz) engineering portfolio · branch `p16-nodejs-event-processing-api`

`eventflow` is a small service that takes in events from your applications, stores them durably and in order, and tells you when a pattern shows up, such as three failed payments for one customer within an hour. It uses the [CloudEvents](https://cloudevents.io/) format, and runs on Node's standard library alone, with no runtime dependencies, so it's also a tour of what Node itself can do: HTTP, streams, backpressure, worker threads and its built-in SQLite. It's for learning from and for small internal uses, not a replacement for Kafka.

[![CI](https://github.com/shux187/PROJECTz/actions/workflows/ci.yml/badge.svg?branch=p16-nodejs-event-processing-api)](https://github.com/shux187/PROJECTz/actions/workflows/ci.yml?query=branch%3Ap16-nodejs-event-processing-api)
[![JavaScript](https://img.shields.io/badge/JavaScript-ES2023-F7DF1E?logo=javascript&logoColor=black)](src)
[![Node 22 | 24 | 26](https://img.shields.io/badge/node-22%20%7C%2024%20%7C%2026-5FA04E?logo=nodedotjs&logoColor=white)](package.json)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

## Features

- **Durable, ordered log.** When you get a 202, the event is committed. Tests kill the real process with SIGKILL during heavy traffic, and every acknowledged event is still there afterwards.
- **Safe to retry.** A source and ID identify an event, as CloudEvents says, so sending one again changes nothing. A different event with a used ID is refused, even if the only difference is a number too large for JavaScript to tell apart.
- **Streaming batches.** Send NDJSON of any size up to the limit. It's read a line at a time as it arrives, with backpressure, so a large batch is never held in memory, and bad lines are reported by number without stopping the rest.
- **Threshold rules.** "This many matching events in this window", optionally per subject, with conditions on the event's data. When one triggers, a new event joins the log.
- **Each event counted exactly once.** A batch's counts and its checkpoint are saved in one transaction, so a crash can't count an event twice or lose one.
- **A live stream.** Server-sent events, replayable from any position, which resume after a reconnection. Streams read from the log, so a slow reader falls behind without using more memory, and one that stops reading is dropped.
- **Exact numbers.** Events are kept as sent, so `12345678901234567890` isn't rounded, even though JavaScript can't hold it.
- **Processing on its own thread.** A large backlog doesn't hold up requests, and if the thread dies it's restarted and carries on from its checkpoint.
- **Clean shutdown, logs and metrics.** Requests in progress finish first, logs are structured and carry a request ID, and metrics are in Prometheus's format, including event loop delay.

## Architecture

```mermaid
flowchart LR
    C[Your applications] -->|"POST event or NDJSON batch"| H
    H -->|"read, stream"| C
    subgraph M["Main thread"]
        H["HTTP server<br/>app.js"]
        B["'appended' events<br/>wake open streams"]
    end
    subgraph W["Worker thread"]
        P["Processor<br/>processor-core.js"]
    end
    H -->|commit| D[("SQLite in WAL mode")]
    D -->|read| H
    H --> B
    H -->|wake| P
    D -->|"events after the checkpoint"| P
    P -->|"counts, triggers and checkpoint,<br/>in one transaction"| D
    P -->|progress| H
```

SQLite calls block whichever thread makes them. The main thread only makes short ones, so requests keep moving. The worker thread does the heavier work, and works out each batch before taking the write lock, so it holds that lock only briefly.

The log is the source of truth, and everything else is derived from it. Each open stream keeps only a position in the log, not a queue of events.

| Node feature | What it does here |
|---|---|
| `node:http` | The whole API, with its timeouts and limits set directly, as there's no framework |
| Streams and async generators | Batches are split into lines as they arrive, and reading more waits until the last lines are dealt with |
| `res.write` and `drain` | The event stream pauses for a slow reader, and drops one that has stopped |
| `node:worker_threads` | The processor, supervised and restarted with increasing delays |
| `node:sqlite` | The log, using two connections, one per thread |
| `EventEmitter` and `AbortSignal` | Waking streams, ending them on shutdown, and the time limit on stalled readers |
| `AsyncLocalStorage` | Carrying the request ID into logs, without passing it around |
| `monitorEventLoopDelay` | Reporting whether anything is blocking the main thread |
| `crypto.timingSafeEqual` | Checking the API key |

The reasons for the main decisions, and their sources, are in [docs/decisions.md](docs/decisions.md).

## Technology stack

| Purpose | Tool | Version |
|---|---|---|
| Runtime | Node.js, with its bundled SQLite | 22.13 or later |
| Language | JavaScript modules, with JSDoc types checked by TypeScript in strict mode | TypeScript 6.0.3 |
| Tests | Vitest, with V8 coverage | 5.1.0 |
| Lint and format | ESLint with typescript-eslint's type-checked rules, Prettier | 10.14.0, 8.72.1, 3.9.10 |
| CI | GitHub Actions, on Linux with Node 22, 24 and 26, and Windows with Node 24 | |

These are all development tools. A check in the tests confirms that the service only imports Node's own modules.

## Prerequisites

- Node.js 22.13 or later. `node:sqlite` is a release candidate in Node 24 and 26, and experimental in 22, where it prints a warning unless started with `npm start`, which hides it.
- `curl`, only to try the examples below.

## Installation

```bash
git clone -b p16-nodejs-event-processing-api --single-branch https://github.com/shux187/PROJECTz.git eventflow
cd eventflow
```

Running the service needs nothing else. Tests and linting need `npm ci`.

## Configuration

Everything comes from environment variables, and the service won't start if any is invalid. [`.env.example`](.env.example) lists them, and `node --env-file=.env` can read such a file.

| Variable | Default | Meaning |
|---|---|---|
| `EVENTFLOW_API_KEY` | required | At least 32 characters. Generate one with `openssl rand -hex 32`. |
| `EVENTFLOW_HOST` | `127.0.0.1` | The address to listen on. |
| `EVENTFLOW_PORT` | `8080` | The port to listen on. |
| `EVENTFLOW_DB` | `eventflow.db` | The database file. |
| `EVENTFLOW_SYNC` | `full` | `full` survives a power cut. `normal` is faster and survives a crash of this process, but a power cut could lose the last few events. |
| `EVENTFLOW_MAX_EVENT_BYTES` | `262144` | The largest event, at least 64 KiB. |
| `EVENTFLOW_MAX_BATCH_BYTES` | `67108864` | The largest batch. |
| `EVENTFLOW_MAX_STREAMS` | `100` | How many event streams can be open at once. |
| `EVENTFLOW_MAX_RULES` | `100` | How many rules can exist. |
| `EVENTFLOW_HEARTBEAT_MS` | `15000` | How often a quiet stream gets a keepalive. |
| `EVENTFLOW_STREAM_STALL_MS` | `30000` | How long a reader can stop reading before it's dropped. |
| `EVENTFLOW_SHUTDOWN_MS` | `10000` | How long requests get to finish during a shutdown. |
| `EVENTFLOW_LOG_LEVEL` | `info` | `debug`, `info`, `warn` or `error`. |

## Usage

Start it, and set up `curl`:

```bash
export EVENTFLOW_API_KEY=$(openssl rand -hex 32)
npm start
```

```bash
B=http://localhost:8080
A="Authorization: Bearer $EVENTFLOW_API_KEY"
CE="Content-Type: application/cloudevents+json"
E='{"specversion":"1.0","id":"order-1","source":"/shop/eu","type":"order.created","subject":"customer-42","data":{"total":"19.99"}}'
```

Send an event, then send it again, which changes nothing:

```console
$ curl -s -w ' [%{http_code}]\n' -X POST $B/v1/events -H "$A" -H "$CE" -d "$E"
{"seq":1,"duplicate":false} [202]
$ curl -s -w ' [%{http_code}]\n' -X POST $B/v1/events -H "$A" -H "$CE" -d "$E"
{"seq":1,"duplicate":true} [200]
```

Add a rule: two orders from one customer within an hour.

```console
$ curl -s -X POST $B/v1/rules -H "$A" -H "Content-Type: application/json" \
    -d '{"name":"big-spender","match":{"type":"order.*"},"group_by":"subject","window_seconds":3600,"threshold":2}'
{"name":"big-spender","match":{"type":"order.*"},"group_by":"subject","window_seconds":3600,"threshold":2,"id":1,"from_seq":1,"created_at":"2026-11-07T07:44:32.131Z"}
```

A rule only counts events after it was created, so the first order doesn't count. Send a batch, one event per line, in a file called `batch.ndjson`, whose last line isn't valid:

```console
$ curl -s -X POST $B/v1/events/batch -H "$A" -H "Content-Type: application/x-ndjson" --data-binary @batch.ndjson
{"accepted":2,"duplicates":0,"rejected":1,"first_seq":2,"last_seq":3,"errors":[{"line":3,"code":"invalid_json","detail":"The body isn't valid JSON."}],"errors_truncated":false}
```

That made two orders from `customer-42`, so the rule triggered:

```console
$ curl -s $B/v1/rules/1/windows -H "$A"
{"rule_id":1,"windows":[{"window_start":"2026-11-07T07:00:00.000Z","group":"customer-42","count":2,"trigger_seq":4}]}
$ curl -N "$B/v1/stream?after=3&type=eventflow.rule.triggered" -H "$A"
retry: 2000

id: 4
data: {"seq":4,"received_at":"2026-11-07T07:44:32.438Z","event":{"specversion":"1.0","id":"rule-1:1794034800000:a045eb33f8797f35ea7d5fad7c5e0d02","source":"urn:eventflow:rules","type":"eventflow.rule.triggered","time":"2026-11-07T07:44:32.432Z","subject":"big-spender","datacontenttype":"application/json","data":{"rule_id":1,"rule":"big-spender","threshold":2,"window_seconds":3600,"window_start":"2026-11-07T07:00:00.000Z","group":"customer-42","trigger_seq":3}}}
```

Read the log, a page at a time:

```console
$ curl -s "$B/v1/events?after=2&limit=1" -H "$A"
{"events":[{"seq":3,"received_at":"2026-11-07T07:44:32.432Z","event":{"specversion":"1.0","id":"order-3","source":"/shop/eu","type":"order.created","subject":"customer-42"}}],"next_after":3,"head":4}
```

Or see it all in one run, on a temporary database, with no setup:

```console
$ npm run demo
Created rule 1: 3 payment events for one customer, within an hour
Sent p-1: 202, seq 1
Sent p-1 again: 200, duplicate true
Sent a batch: 3 accepted, 1 rejected (line 3: id must be a non-empty string of allowed characters)
The stream delivered: eventflow.rule.triggered, rule repeated-payment-failures, group customer-42
A number too large for JavaScript is intact: "amount":12345678901234567890
Window for customer-42: 3 events
Window for customer-7: 1 events
```

## API documentation

Everything except `/healthz` and `/readyz` needs `Authorization: Bearer <key>`.

| Method and path | What it does | Success |
|---|---|---|
| `POST /v1/events` | Adds one event, sent as `application/cloudevents+json` or `application/json` | 202 if new, 200 if a duplicate |
| `POST /v1/events/batch` | Adds events from NDJSON, sent as `application/x-ndjson` | 200, with a summary |
| `GET /v1/events` | Reads the log. `after`, `limit` (1 to 1000) and `type` (exact). A page also stops at about 4 MiB, so keep going from `next_after` until `events` is empty. | 200 |
| `GET /v1/events/{seq}` | Reads one event, with `processed` and `dead_letter` | 200 |
| `GET /v1/stream` | Server-sent events. `after` and `type` (exact). Starts from now unless given `after` or `Last-Event-ID`. | 200 |
| `POST /v1/rules` | Creates a rule | 201 |
| `GET /v1/rules`, `GET /v1/rules/{id}` | Reads rules | 200 |
| `DELETE /v1/rules/{id}` | Deletes a rule and its windows. Events it already triggered stay in the log. | 204 |
| `GET /v1/rules/{id}/windows` | Recent windows, newest first. `limit` (1 to 1000) | 200 |
| `GET /metrics` | Metrics, in Prometheus's text format | 200 |
| `GET /healthz` | Whether the process is up | 200 |
| `GET /readyz` | Whether it's ready, which needs the processor thread to be running | 200 or 503 |

**Events** follow [CloudEvents 1.0.2](https://github.com/cloudevents/spec/blob/v1.0.2/cloudevents/spec.md). `specversion`, `id`, `source` and `type` are required. Types starting `eventflow.` and sources starting `urn:eventflow:` are reserved for this service. `id` and `type` can be up to 256 characters, and `source` and `subject` up to 1024. An object can't have the same key twice, as parsers disagree on which one wins, so a consumer could otherwise read something different from what was checked.

**Rules:**

| Field | Required | Meaning |
|---|---|---|
| `name` | yes | Up to 64 lower-case letters, digits, `.`, `_` or `-`, and unique. |
| `match.type` | yes | An exact type, a prefix such as `order.*`, or `*`. |
| `match.source`, `match.subject` | no | Exact values. |
| `where` | no | Up to 8 conditions on the event's data, such as `{"customer.tier":"gold"}`. Each value must match exactly. |
| `window_seconds` | yes | From 1 to 604800. Windows are fixed periods, based on when events were received. |
| `threshold` | yes | From 1 to 1000000. It triggers once per window, when the count reaches this. |
| `group_by` | no | `subject`, to count each subject separately. Events with no subject are then skipped. |

**Errors** are [RFC 9457](https://www.rfc-editor.org/rfc/rfc9457.html) problem details, as `application/problem+json`, with a stable `code`:

```json
{"type":"urn:eventflow:problem:invalid_event","title":"Unprocessable Content","status":422,"detail":"This isn't a valid CloudEvent.","code":"invalid_event","errors":[{"field":"id","message":"must be a non-empty string of allowed characters"}]}
```

| Status | Codes |
|---|---|
| 400 | `invalid_json`, `invalid_utf8`, `invalid_query` |
| 401 | `unauthorized` |
| 404 | `not_found`, `event_not_found`, `rule_not_found` |
| 405 | `method_not_allowed` |
| 409 | `id_conflict`, `rule_exists`, `too_many_rules` |
| 413 | `body_too_large`, `batch_too_large`, which includes the summary of what was kept |
| 415 | `unsupported_media_type` |
| 422 | `invalid_event`, `invalid_rule` |
| 500 | `internal_error` |
| 503 | `busy`, `storage_full`, `too_many_streams`, all with `Retry-After` |

## Testing

```bash
npm ci
npm run lint
npm run typecheck
npm run test:coverage
```

There are 377 tests. Locally on Windows 375 pass and 2 are skipped, as file permissions and SIGTERM work differently there. Those 2 run in CI on Linux. Coverage of `src/` is 100% of lines, 99.69% of statements and 98.04% of branches. `src/processor-worker.js` is left out, as it runs on a thread this coverage can't see, and `bin/` runs as a separate process. The tests below exercise both for real.

- **Real crashes:** several clients send events to the real program, it's killed with SIGKILL mid-traffic, twice, and restarted. Every acknowledged event must still be there, each counted once by a rule, with no duplicate triggers.
- **Real sockets:** the API tests use real HTTP, including raw sockets for a reader that stops reading, and a request caught part way through a shutdown.
- **Real threads:** the processor runs on a real worker thread, with test threads that crash, or refuse to stop.
- **Hostile input:** invalid UTF-8, absurd nesting, oversized lines, lone surrogates, and 30 February.

## Security considerations

- **Authentication:** one shared API key, compared in constant time. There are no per-client keys or permissions, and changing the key needs a restart.
- **Encryption:** there's no TLS. It listens on `127.0.0.1` by default, and anything else should be behind a proxy that provides it. Without one, the key travels in the clear.
- **Rate limits:** there are none, beyond the size and stream limits, so a proxy should provide those too.
- **Logs:** they record the method, route, status and timing, and never the key, a query string or an event's contents.
- **Limits:** event, batch and header sizes, nesting depth, the size of a page of results, open streams, the number of rules, and timeouts on headers and on requests.
- **Rules can't run code:** they're data, and their patterns aren't regular expressions. Conditions can only read an event's own data, so a path can't reach `__proto__`.
- **The database isn't encrypted.** On Linux and macOS it's only readable by its owner. On Windows it relies on the folder's permissions.
- **Audit status:** this has automated checks and an independent code review, not a security audit.

## Known limitations

- **The log only grows.** Nothing removes old events, so disk use is unbounded. Rule windows are removed once processing is 8 days past them.
- **One process.** It doesn't scale out. A second process on the same file wouldn't corrupt anything, but its streams would only notice the other's events at each keepalive.
- **Writes block the main thread briefly.** With `EVENTFLOW_SYNC=full`, each commit waits for the disk, and if the worker holds the write lock a request can wait for it, for at most 2 seconds, after which it gets a 503. `eventflow_event_loop_delay_p99_seconds` shows how much this matters for you.
- **Reading the largest events blocks briefly too.** A page stops at about 4 MiB, but reading and sending one still holds up other requests. The re-check measured a health check waiting up to 928 ms while 1,000 events of 250 KB were paged through. With events of normal size, this is small.
- **Windows are fixed periods, based on arrival time.** Five events split across a boundary don't count together, and a client's own `time` attribute is ignored.
- **A rule only sees events after it was created,** and a deleted rule can't be brought back.
- **A failed request isn't always a failed write.** If the connection drops, the event may have been stored, so send it again with the same ID. A batch that fails part way keeps what it had committed, and is safe to send again.
- **Comparing a resent event is strict about numbers.** `1` and `1.0` count as different, so a producer that changes how it writes numbers between retries gets a 409. Key order and string escapes don't matter.
- **`data` isn't checked against `datacontenttype` or `dataschema`.** Those are stored as they're sent.
- **`group_by` can create many windows,** one per subject per window period, kept for about 8 days.
- **Browsers can't use the stream directly,** as `EventSource` can't set an `Authorization` header.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). This project follows the [Code of Conduct](CODE_OF_CONDUCT.md), and vulnerabilities are reported as described in [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE).
