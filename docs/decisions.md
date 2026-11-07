# Decisions

The main decisions in this project, why they were made, and where the facts behind them came from. Sources were read on 2026-11-07.

## Format

| Decision | Why | Source |
|---|---|---|
| Events are CloudEvents 1.0.2, in its JSON format | It's a real standard, so existing producers and tools can use it, and it has already settled the awkward questions about identity and types. | [CloudEvents spec](https://github.com/cloudevents/spec/blob/v1.0.2/cloudevents/spec.md), [JSON format](https://github.com/cloudevents/spec/blob/v1.0.2/cloudevents/formats/json-format.md) |
| A source and ID together identify an event | The spec says producers must keep `source` + `id` unique for each distinct event, and that consumers may assume events with the same ones are duplicates. | [CloudEvents spec, `id`](https://github.com/cloudevents/spec/blob/v1.0.2/cloudevents/spec.md#id) |
| A different event with a used ID is refused, rather than treated as a duplicate | The spec allows treating it as a duplicate, but this is usually a bug in the producer, and silently dropping that event would hide it. Key order and string escapes don't count as different. Numbers are compared as written, as comparing parsed values would treat two numbers that round to the same double as equal, which an audit found. | This project's design and tests |
| Repeated keys in an object are refused | RFC 8259 says names should be unique, and that parsers behave differently when they aren't. Events are stored as sent, so a consumer's parser could otherwise read a different type or source from the one this service checked, including a reserved one. An audit showed that could forge a trigger. | [RFC 8259, section 4](https://www.rfc-editor.org/rfc/rfc8259.html#section-4) |
| An extension integer must be written as digits | The JSON format only allows an integer's digits and a minus sign, so `1.0` and `1e2` aren't integers, even though JavaScript parses them as such. | [JSON format, section 2.2](https://github.com/cloudevents/spec/blob/v1.0.2/cloudevents/formats/json-format.md#22-type-system-mapping) |
| Attribute strings refuse control characters, surrogates and noncharacters | The spec's String type disallows them. It also stops two different lone surrogates from becoming the same stored ID. | [CloudEvents spec, type system](https://github.com/cloudevents/spec/blob/v1.0.2/cloudevents/spec.md#type-system) |
| A null attribute counts as not set | The JSON format says a decoder must treat it that way. | [JSON format, section 2.2](https://github.com/cloudevents/spec/blob/v1.0.2/cloudevents/formats/json-format.md#22-type-system-mapping) |
| The default event limit is 256 KiB, and can't be set below 64 KiB | The spec says consumers should accept at least 64 KByte. | [CloudEvents spec, size limits](https://github.com/cloudevents/spec/blob/v1.0.2/cloudevents/spec.md#size-limits) |
| Batches are NDJSON, not the spec's JSON array | An array can't be split as it arrives without a streaming JSON parser. The spec says the batch format is separate, and a JSON format implementation needn't support it. | [JSON format, section 4](https://github.com/cloudevents/spec/blob/v1.0.2/cloudevents/formats/json-format.md#4-json-batch-format) |
| An event is stored as the text that was sent, minus the whitespace between tokens | `JSON.parse` rounds `12345678901234567890`, and turns `1e999` into `Infinity`, which `JSON.stringify` writes as `null`. A log shouldn't alter what it's given. | This project's tests |
| Errors are RFC 9457 problem details, with a `urn:` type | It's the standard for this. The RFC says a `type` URI may be non-resolvable, and this repository is private, so a URL couldn't be opened anyway. | [RFC 9457, section 3.1.1](https://www.rfc-editor.org/rfc/rfc9457.html#section-3.1.1) |
| Bearer tokens accept any case of `Bearer` | RFC 9110 says an authentication scheme is a case-insensitive token. | [RFC 9110, section 11.1](https://www.rfc-editor.org/rfc/rfc9110.html#section-11.1) |

## Storage

| Decision | Why | Source |
|---|---|---|
| SQLite through `node:sqlite`, rather than a log file of its own | Durability and crash recovery are hard to get right, and SQLite already has. Using a module built into Node also keeps runtime dependencies at zero. | Node's docs: [Stability 1.2, release candidate](https://nodejs.org/docs/latest-v24.x/api/sqlite.html) in 24 and 26 |
| `synchronous=FULL` by default, in WAL mode | SQLite says FULL is durable in WAL mode. With NORMAL, a commit might roll back after a power loss, though transactions survive a crash of the application either way. A 202 is a promise, so the safe setting is the default, and `normal` is offered with that cost stated. | [SQLite: PRAGMA synchronous](https://www.sqlite.org/pragma.html#pragma_synchronous) |
| Sequence numbers come from `AUTOINCREMENT` | They're never reused. SQLite only allows one writer at a time, so they become visible in order, and a reader asking for everything after a number can't miss one that commits later. | [SQLite: AUTOINCREMENT](https://www.sqlite.org/autoinc.html) |
| It looks for an existing event before inserting, rather than using `ON CONFLICT` | Testing showed an `ON CONFLICT` insert that inserts nothing still uses up a number. The transaction already holds the write lock, so looking first has no race. | This project's tests |

## Processing

| Decision | Why | Source |
|---|---|---|
| The processor runs on a worker thread | `node:sqlite` calls are synchronous, so they block whichever thread makes them. Node's docs say workers are for CPU-intensive JavaScript, and this is synchronous work that would otherwise hold up requests. | [Node: worker threads](https://nodejs.org/docs/latest-v24.x/api/worker_threads.html) |
| Each thread has its own connection, and they only exchange small messages | A connection can't be shared between threads, and the database is already the shared state. A lost message only delays things until the next poll, as the processor also checks once a second. | This project's design |
| Old windows are removed by how far processing has got, not by the clock | Windows are removed after 8 days. Measured by the clock, a backlog older than that deleted windows it still needed, and lost counts. An audit found this. | This project's tests |
| A batch is worked out first, then saved in one short transaction | It keeps the write lock for as little time as possible, since a request waiting for that lock blocks the main thread. | This project's design |
| Counts, trigger events and the checkpoint are saved in one transaction | A crash then can't count an event twice or lose one. This is exactly-once within this database. It says nothing about what a consumer does after reading a trigger. | This project's crash test |
| Saving a batch checks the checkpoint hasn't moved | It's a guard against two processors, such as a thread that was meant to have stopped, double counting. | This project's tests |
| A trigger's ID comes from its rule, window and group | The same trigger always has the same identity, as CloudEvents intends. | This project's design |
| An event that can't be handled goes to `dead_letters`, and processing carries on | One bad event shouldn't stop everything after it. Matching happens before any counting, so it leaves no partial counts. | This project's tests |
| Rules skip the service's own events | A rule that matched its own output could otherwise set itself off. | This project's design |
| Windows use arrival time, not the event's `time` | It's simple and can't be manipulated by a client's clock. Windows based on event time need a way to handle late events, which is a project in itself. | This project's design |
| Rule patterns aren't regular expressions | A bad regular expression could make the processor take unbounded time. | This project's design |

## HTTP

| Decision | Why | Source |
|---|---|---|
| `node:http` directly, with no framework | Showing what Node does is the point of this project, and the limits and failure modes stay visible. | This project's goal |
| Request bodies are read with `req.iterator({ destroyOnReturn: false })` | Leaving a plain `for await` early destroys the stream, and with it the socket, so an oversized request couldn't be told why it was refused. Node marks this API stable from v24. It's older but experimental in v22, and CI runs on both. | [Node: `readable.iterator()`](https://nodejs.org/docs/latest-v24.x/api/stream.html#readableiteratoroptions) |
| A batch's response is a summary at the end, not a stream of results | Sending results while reading can deadlock: the server waits for the client to read, while the client is still busy sending. Errors are limited to the first 100, so the response stays small. | This project's design |
| Pages of results and processor batches stop at a size as well as a count | 1000 events of the largest size would be 256 MiB in one response, and a stall for everything else on the event loop. An audit measured this. | This project's tests |
| Batches commit every 500 events or 4 MiB | That limits how much is held in memory, as 500 large events would otherwise be 128 MiB. | This project's design |
| Streams read from the log instead of having their own queues | A slow reader then costs no memory. It only falls behind, and reconnecting uses the same code path as reading. | This project's design |
| A stream keeps to `Last-Event-ID`, with a keepalive comment every 15 seconds | That's how the HTML standard says server-sent events resume, and it recommends a comment line every 15 seconds or so for proxies that drop idle connections. | [HTML standard, section 9.2](https://html.spec.whatwg.org/multipage/server-sent-events.html) |
| A stream that fails part way is cut off, not ended | A normal end would tell the reader it had received everything. | This project's tests |
| A stalled reader's connection is destroyed, not ended | Ending it waits to send what's queued, to a reader that isn't reading, so the connection would stay open. Testing found this. | This project's tests |
| Requests in progress get `Connection: close` during a shutdown | `server.close()` only closes connections that are idle at that moment, so one that finishes later would stay open waiting for another request. | [Node: `server.closeIdleConnections()`](https://nodejs.org/docs/latest-v24.x/api/http.html#servercloseidleconnections) |
| Keys are compared as SHA-256 digests with `timingSafeEqual` | `timingSafeEqual` needs inputs of equal length. Digests give it that, without revealing the length of the key. | [Node: `crypto.timingSafeEqual`](https://nodejs.org/docs/latest-v24.x/api/crypto.html#cryptotimingsafeequala-b) |
| Metrics use Prometheus's text format, version 0.0.4 | It's the format Prometheus documents, and it's simple to write by hand. Labels only come from fixed sets, so a client can't create unlimited series. | [Prometheus: exposition formats](https://prometheus.io/docs/instrumenting/exposition_formats/) |
| JavaScript with JSDoc types, rather than TypeScript | It's this portfolio's JavaScript project, and it runs as written with no build step. `tsc` in strict mode still checks all of it. | This project's goal |
