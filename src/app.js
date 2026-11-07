/** The HTTP API, built directly on node:http, with streaming ingest and a live event stream. */

import { createHash, randomUUID, timingSafeEqual } from "node:crypto";
import { EventEmitter, once } from "node:events";
import { createServer } from "node:http";
import { monitorEventLoopDelay } from "node:perf_hooks";

import { parseEventBytes } from "./cloudevents.js";
import { ProblemError } from "./errors.js";
import {
  checkContentLength,
  chunksOf,
  parseLimit,
  parseQuery,
  parseSequence,
  readBody,
  requireContentType,
  sendJson,
  sendProblem,
  sendText,
  splitTarget,
} from "./http.js";
import { createLogger, requestContext } from "./log.js";
import { Metrics } from "./metrics.js";
import { readLines } from "./ndjson.js";
import { startProcessor } from "./processor.js";
import { validateRule } from "./rules.js";
import { Store } from "./store.js";

const REQUEST_ID = /^[A-Za-z0-9._-]{1,64}$/;
const MAX_RULE_BYTES = 64 * 1024;
const MAX_REPORTED_ERRORS = 100;
const COMMIT_EVENTS = 500;
const COMMIT_BYTES = 4 * 1024 * 1024;
const STREAM_PAGE = 200;
const DEFAULT_PAGE = 100;
const MAX_PAGE = 1000;
// However many rows were asked for, a page stops about here, so one request can't load 256 MiB.
const MAX_PAGE_CHARS = 4 * 1024 * 1024;
const SQLITE_BUSY = 5;
const SQLITE_LOCKED = 6;
const SQLITE_FULL = 13;

/**
 * @typedef {import("./config.js").Config} Config
 * @typedef {import("node:http").IncomingMessage} Request
 * @typedef {import("node:http").ServerResponse} Response
 * @typedef {import("./rules.js").EventRow} EventRow
 * @typedef {{ req: Request, res: Response, params: string[], search: string }} Context
 */

/** @param {string} text */
const sha256 = (text) => createHash("sha256").update(text).digest();

/** @param {number} time */
const iso = (time) => new Date(time).toISOString();

/**
 * Built by hand, as the stored text is exact and parsing it would round large numbers.
 *
 * @param {EventRow} row
 */
const renderRow = (row) =>
  `{"seq":${row.seq},"received_at":"${iso(row.received_at)}","event":${row.raw}}`;

/** @param {import("./rules.js").Rule} rule */
const renderRule = (rule) => ({ ...rule, created_at: iso(rule.created_at) });

/**
 * @param {unknown} error
 * @returns {ProblemError | null}
 */
function storageProblem(error) {
  const failure = /** @type {{ code?: string, errcode?: number }} */ (error);
  if (failure?.code !== "ERR_SQLITE_ERROR" || failure.errcode === undefined) return null;
  const primary = failure.errcode & 0xff;
  if (primary === SQLITE_BUSY || primary === SQLITE_LOCKED) {
    return new ProblemError(503, "busy", "The database is busy. Try again shortly.", {
      headers: { "Retry-After": "1" },
    });
  }
  if (primary === SQLITE_FULL) {
    return new ProblemError(503, "storage_full", "There's no room left to store events.", {
      headers: { "Retry-After": "60" },
    });
  }
  return null;
}

/**
 * @param {{
 *   config: Config,
 *   log?: import("./log.js").Logger,
 *   workerUrl?: URL,
 * }} options
 */
export function createApp({ config, log = createLogger({ level: config.logLevel }), workerUrl }) {
  const store = new Store(config.dbPath, { sync: config.sync });
  const metrics = new Metrics();
  const apiKeyDigest = sha256(config.apiKey);
  const shutdown = new AbortController();
  const eventLoopDelay = monitorEventLoopDelay({ resolution: 20 });
  eventLoopDelay.enable();

  // Tells open streams there's something new. They then read it from the log themselves, so a slow
  // reader falls behind in the log instead of building up a queue in memory.
  const appended = new EventEmitter();
  appended.setMaxListeners(config.maxStreams + 1);

  const processor = startProcessor({
    dbPath: config.dbPath,
    sync: config.sync,
    log,
    ...(workerUrl === undefined ? {} : { workerUrl }),
    onProgress: ({ triggered }) => {
      if (triggered > 0) appended.emit("appended");
    },
  });

  /** @type {Set<Response>} */
  const inFlight = new Set();
  let activeStreams = 0;
  let draining = false;
  /** @type {Promise<void> | null} */
  let closing = null;

  const afterAppend = () => {
    appended.emit("appended");
    processor.wake();
  };

  /**
   * @param {Request} req
   */
  function authenticate(req) {
    // RFC 9110 says the scheme's name isn't case-sensitive.
    const token = /^bearer +(.*)$/i.exec(req.headers.authorization ?? "")?.[1] ?? "";
    // Comparing digests means the comparison takes the same time whatever the length of the guess.
    if (!timingSafeEqual(sha256(token), apiKeyDigest)) {
      throw new ProblemError(401, "unauthorized", "Send a valid API key as a bearer token.", {
        headers: { "WWW-Authenticate": 'Bearer realm="eventflow"' },
      });
    }
  }

  /** @param {Context} context */
  function health({ res }) {
    sendJson(res, 200, { status: "ok" });
  }

  /** @param {Context} context */
  function ready({ res }) {
    const { running } = processor.status();
    if (draining || !running) {
      sendJson(res, 503, { status: draining ? "draining" : "processor_down" });
    } else {
      sendJson(res, 200, { status: "ready" });
    }
  }

  /** @param {Context} context */
  function metricsRoute({ res }) {
    const head = store.head();
    const status = processor.status();
    const text = metrics.render([
      { name: "eventflow_log_head", help: "The newest sequence number.", value: head },
      {
        name: "eventflow_processor_checkpoint",
        help: "The last sequence number the processor has finished.",
        value: status.checkpoint,
      },
      {
        name: "eventflow_processor_lag_events",
        help: "Events the processor hasn't reached yet.",
        value: Math.max(0, head - status.checkpoint),
      },
      {
        name: "eventflow_processor_restarts_total",
        help: "How many times the processor thread has been restarted.",
        value: status.restarts,
      },
      {
        name: "eventflow_dead_letters_total",
        help: "Events the processor couldn't handle.",
        value: store.countDeadLetters(),
      },
      {
        name: "eventflow_streams_active",
        help: "Open event streams.",
        value: activeStreams,
      },
      {
        name: "eventflow_event_loop_delay_p99_seconds",
        help: "The 99th percentile event loop delay since the last scrape.",
        value: eventLoopDelay.percentile(99) / 1e9,
      },
    ]);
    eventLoopDelay.reset();
    sendText(res, 200, text, "text/plain; version=0.0.4; charset=utf-8");
  }

  /** @param {Context} context */
  async function postEvent({ req, res, search }) {
    parseQuery(search, []);
    requireContentType(req, ["application/cloudevents+json", "application/json"]);
    const event = parseEventBytes(await readBody(req, config.maxEventBytes));
    const [result] = store.appendMany([event], Date.now());
    const { status, seq } = /** @type {import("./store.js").AppendResult} */ (result);
    if (status === "conflict") {
      metrics.increment("eventflow_events_rejected_total", { reason: "id_conflict" });
      throw new ProblemError(
        409,
        "id_conflict",
        "This source already sent a different event with this ID.",
        { extras: { seq } },
      );
    }
    if (status === "duplicate") {
      metrics.increment("eventflow_events_duplicate_total");
      sendJson(res, 200, { seq, duplicate: true }, { Location: `/v1/events/${seq}` });
      return;
    }
    metrics.increment("eventflow_events_accepted_total");
    afterAppend();
    sendJson(res, 202, { seq, duplicate: false }, { Location: `/v1/events/${seq}` });
  }

  /** @param {Context} context */
  async function postBatch({ req, res, search }) {
    parseQuery(search, []);
    requireContentType(req, ["application/x-ndjson", "application/jsonl"]);
    checkContentLength(req, config.maxBatchBytes, "batch_too_large");

    const summary = {
      accepted: 0,
      duplicates: 0,
      rejected: 0,
      first_seq: /** @type {number | null} */ (null),
      last_seq: /** @type {number | null} */ (null),
      errors: /** @type {Record<string, unknown>[]} */ ([]),
      errors_truncated: false,
    };

    /**
     * @param {number} line
     * @param {string} code
     * @param {string} detail
     * @param {unknown} [fields]
     */
    const reject = (line, code, detail, fields) => {
      summary.rejected += 1;
      metrics.increment("eventflow_events_rejected_total", { reason: code });
      if (summary.errors.length < MAX_REPORTED_ERRORS) {
        summary.errors.push({
          line,
          code,
          detail,
          ...(fields === undefined ? {} : { errors: fields }),
        });
      } else {
        summary.errors_truncated = true;
      }
    };

    /** @type {{ line: number, event: import("./cloudevents.js").ParsedEvent }[]} */
    let pending = [];
    let pendingBytes = 0;

    const commit = () => {
      if (pending.length === 0) return;
      const results = store.appendMany(
        pending.map((entry) => entry.event),
        Date.now(),
      );
      let accepted = 0;
      results.forEach((result, index) => {
        if (result.status === "accepted") {
          accepted += 1;
          summary.first_seq ??= result.seq;
          summary.last_seq = result.seq;
        } else if (result.status === "duplicate") {
          summary.duplicates += 1;
          metrics.increment("eventflow_events_duplicate_total");
        } else {
          const { line } = /** @type {{ line: number }} */ (pending[index]);
          reject(line, "id_conflict", "This source already sent a different event with this ID.");
        }
      });
      pending = [];
      pendingBytes = 0;
      if (accepted > 0) {
        summary.accepted += accepted;
        metrics.increment("eventflow_events_accepted_total", {}, accepted);
        afterAppend();
      }
    };

    try {
      const lines = readLines(chunksOf(req), {
        maxLineBytes: config.maxEventBytes,
        maxTotalBytes: config.maxBatchBytes,
      });
      for await (const { line, bytes } of lines) {
        if (bytes === null || bytes.length > config.maxEventBytes) {
          reject(line, "event_too_large", `An event can be at most ${config.maxEventBytes} bytes.`);
          continue;
        }
        try {
          pending.push({ line, event: parseEventBytes(bytes) });
          pendingBytes += bytes.length;
        } catch (error) {
          if (!(error instanceof ProblemError)) throw error;
          reject(line, error.code, error.detail, error.extras["errors"]);
          continue;
        }
        if (pending.length >= COMMIT_EVENTS || pendingBytes >= COMMIT_BYTES) commit();
      }
      commit();
    } catch (error) {
      if (!(error instanceof ProblemError && error.code === "batch_too_large")) throw error;
      // What came before the limit is good, and the caller needs to know it's been kept.
      commit();
      throw new ProblemError(413, error.code, error.detail, { extras: summary });
    }
    sendJson(res, 200, summary);
  }

  /** @param {Context} context */
  function listEvents({ res, search }) {
    const query = parseQuery(search, ["after", "limit", "type"]);
    const afterText = query.get("after");
    const after = afterText === undefined ? 0 : parseSequence(afterText, "after");
    const limit = parseLimit(query.get("limit"), DEFAULT_PAGE, MAX_PAGE);
    const rows = store.readEvents({
      after,
      limit,
      type: query.get("type"),
      maxChars: MAX_PAGE_CHARS,
    });
    const nextAfter = rows.at(-1)?.seq ?? after;
    const body = `{"events":[${rows.map(renderRow).join(",")}],"next_after":${nextAfter},"head":${store.head()}}`;
    sendText(res, 200, body, "application/json");
  }

  /** @param {Context} context */
  function getEvent({ res, params, search }) {
    parseQuery(search, []);
    const seq = Number(params[0]);
    const row = store.getEvent(seq);
    if (row === undefined) {
      throw new ProblemError(404, "event_not_found", "There's no event with this sequence number.");
    }
    const dead = store.getDeadLetter(seq);
    const deadLetter =
      dead === undefined ? null : { error: dead.error, failed_at: iso(dead.failed_at) };
    const body = `{"seq":${row.seq},"received_at":"${iso(row.received_at)}","processed":${
      seq <= store.checkpoint()
    },"dead_letter":${JSON.stringify(deadLetter)},"event":${row.raw}}`;
    sendText(res, 200, body, "application/json");
  }

  /**
   * Resolves when something's been added, the wait is over, or the stream is ending.
   *
   * @param {AbortSignal} signal
   * @param {number} milliseconds
   * @returns {Promise<"appended" | "timeout" | "aborted">}
   */
  function nextAppend(signal, milliseconds) {
    return new Promise((resolve) => {
      /** @param {"appended" | "timeout" | "aborted"} result */
      const finish = (result) => {
        clearTimeout(timer);
        appended.off("appended", onAppended);
        signal.removeEventListener("abort", onAbort);
        resolve(result);
      };
      const onAppended = () => finish("appended");
      const onAbort = () => finish("aborted");
      const timer = setTimeout(() => finish("timeout"), milliseconds);
      appended.on("appended", onAppended);
      signal.addEventListener("abort", onAbort, { once: true });
    });
  }

  /**
   * Server-sent events, from the log. There's no await between reading the log and starting to wait
   * in the loop below, and JavaScript runs one thing at a time, so no wake-up can be missed.
   *
   * @param {Context} context
   */
  async function stream({ req, res, search }) {
    const query = parseQuery(search, ["after", "type"]);
    const lastEventId = req.headers["last-event-id"];
    const afterText = query.get("after");
    /** @type {number} */
    let cursor;
    if (typeof lastEventId === "string") cursor = parseSequence(lastEventId, "Last-Event-ID");
    else if (afterText !== undefined) cursor = parseSequence(afterText, "after");
    else cursor = store.head();

    if (activeStreams >= config.maxStreams) {
      throw new ProblemError(503, "too_many_streams", "There are too many open streams.", {
        headers: { "Retry-After": "5" },
      });
    }

    const type = query.get("type");
    const closed = new AbortController();
    res.once("close", () => closed.abort());
    const signal = AbortSignal.any([closed.signal, shutdown.signal]);

    /** @param {string} text */
    const write = async (text) => {
      if (res.write(text)) return;
      // A reader that stops reading gets dropped, rather than holding a slot for ever.
      await once(res, "drain", {
        signal: AbortSignal.any([signal, AbortSignal.timeout(config.streamStallMs)]),
      });
    };

    let failed = false;
    activeStreams += 1;
    try {
      res.writeHead(200, { "Content-Type": "text/event-stream", "X-Accel-Buffering": "no" });
      await write("retry: 2000\n\n");
      while (!signal.aborted) {
        const rows = store.readEvents({
          after: cursor,
          limit: STREAM_PAGE,
          type,
          maxChars: MAX_PAGE_CHARS,
        });
        for (const row of rows) {
          cursor = row.seq;
          await write(`id: ${row.seq}\ndata: ${renderRow(row)}\n\n`);
        }
        if (rows.length === 0) {
          const result = await nextAppend(signal, config.heartbeatMs);
          if (result === "timeout") await write(": keepalive\n\n");
        }
      }
    } catch (error) {
      const failure = /** @type {{ name?: string, cause?: { name?: string } }} */ (error);
      if (failure.name !== "AbortError") {
        // Ending it normally would tell the reader it had everything. The caller cuts it instead.
        failed = true;
        throw error;
      }
      if (failure.cause?.name === "TimeoutError") {
        log.warn("dropped a stream that stopped reading");
        // Ending it normally would wait to send what's queued, to a reader that isn't reading.
        res.destroy();
      }
    } finally {
      activeStreams -= 1;
      if (!failed && !res.destroyed) res.end();
    }
  }

  /** @param {Context} context */
  async function createRule({ req, res, search }) {
    parseQuery(search, []);
    requireContentType(req, ["application/json"]);
    const body = await readBody(req, MAX_RULE_BYTES);
    /** @type {unknown} */
    let input;
    try {
      input = JSON.parse(new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(body));
    } catch {
      throw new ProblemError(400, "invalid_json", "The body isn't valid JSON.");
    }
    const rule = store.createRule(validateRule(input), {
      maxRules: config.maxRules,
      now: Date.now(),
    });
    sendJson(res, 201, renderRule(rule), { Location: `/v1/rules/${rule.id}` });
  }

  /** @param {Context} context */
  function listRules({ res, search }) {
    parseQuery(search, []);
    sendJson(res, 200, { rules: store.listRules().map(renderRule) });
  }

  /** @param {string | undefined} text */
  function findRule(text) {
    const rule = store.getRule(Number(text));
    if (rule === undefined) {
      throw new ProblemError(404, "rule_not_found", "There's no rule with this ID.");
    }
    return rule;
  }

  /** @param {Context} context */
  function getRule({ res, params, search }) {
    parseQuery(search, []);
    sendJson(res, 200, renderRule(findRule(params[0])));
  }

  /** @param {Context} context */
  function deleteRule({ res, params, search }) {
    parseQuery(search, []);
    if (!store.deleteRule(Number(params[0]))) {
      throw new ProblemError(404, "rule_not_found", "There's no rule with this ID.");
    }
    res.writeHead(204);
    res.end();
  }

  /** @param {Context} context */
  function listWindows({ res, params, search }) {
    const query = parseQuery(search, ["limit"]);
    const rule = findRule(params[0]);
    const limit = parseLimit(query.get("limit"), DEFAULT_PAGE, MAX_PAGE);
    const windows = store.listWindows(rule.id, limit).map((window) => ({
      window_start: iso(window.window_start),
      group: window.group_key === "" ? null : window.group_key,
      count: window.count,
      trigger_seq: window.trigger_seq,
    }));
    sendJson(res, 200, { rule_id: rule.id, windows });
  }

  /**
   * @param {string} method
   * @param {string} pattern
   * @param {(context: Context) => void | Promise<void>} handler
   * @param {{ open?: boolean }} [options]
   */
  const route = (method, pattern, handler, options = {}) => ({
    method,
    pattern,
    regex: new RegExp(`^${pattern.replaceAll(/:[a-z]+/g, "(0|[1-9][0-9]{0,14})")}$`),
    handler,
    open: options.open === true,
  });

  const routes = [
    route("GET", "/healthz", health, { open: true }),
    route("GET", "/readyz", ready, { open: true }),
    route("GET", "/metrics", metricsRoute),
    route("POST", "/v1/events", postEvent),
    route("GET", "/v1/events", listEvents),
    route("POST", "/v1/events/batch", postBatch),
    route("GET", "/v1/events/:seq", getEvent),
    route("GET", "/v1/stream", stream),
    route("POST", "/v1/rules", createRule),
    route("GET", "/v1/rules", listRules),
    route("GET", "/v1/rules/:id", getRule),
    route("DELETE", "/v1/rules/:id", deleteRule),
    route("GET", "/v1/rules/:id/windows", listWindows),
  ];

  /**
   * @param {Request} req
   * @param {Response} res
   * @param {{ label: string }} tracking
   */
  async function dispatch(req, res, tracking) {
    const { path, search } = splitTarget(req.url ?? "");
    const atPath = routes.filter((candidate) => candidate.regex.test(path));
    const match = atPath.find(
      (candidate) =>
        candidate.method === req.method ||
        // Health checks often use HEAD. The other routes don't need it, and a stream couldn't honour it.
        (req.method === "HEAD" && candidate.method === "GET" && candidate.open),
    );
    // Everything but the open routes needs the key, so an anonymous caller can't map the API.
    if (match?.open !== true) authenticate(req);
    if (match === undefined) {
      if (atPath.length === 0) throw new ProblemError(404, "not_found", "There's nothing here.");
      throw new ProblemError(405, "method_not_allowed", "This path doesn't support that method.", {
        headers: { Allow: atPath.map((candidate) => candidate.method).join(", ") },
      });
    }
    tracking.label = match.pattern;
    const params = (match.regex.exec(path) ?? []).slice(1);
    await match.handler({ req, res, params, search });
  }

  /**
   * @param {Request} req
   * @param {Response} res
   * @param {string} requestId
   */
  async function handle(req, res, requestId) {
    const started = performance.now();
    /** @type {{ label: string }} */
    const tracking = { label: "unmatched" };
    res.setHeader("X-Request-Id", requestId);
    res.setHeader("X-Content-Type-Options", "nosniff");
    res.setHeader("Cache-Control", "no-store");
    if (draining) res.setHeader("Connection", "close");
    inFlight.add(res);
    res.once("close", () => {
      inFlight.delete(res);
      metrics.increment("eventflow_http_requests_total", {
        route: tracking.label,
        status: res.statusCode,
      });
      log.info("request", {
        request_id: requestId,
        method: req.method,
        route: tracking.label,
        status: res.statusCode,
        duration_ms: Math.round(performance.now() - started),
      });
    });
    try {
      await dispatch(req, res, tracking);
    } catch (error) {
      // Not req.destroyed, which is also true of any request whose body has been read to the end.
      if (req.socket.destroyed && !(error instanceof ProblemError)) {
        log.debug("the client went away", { route: tracking.label });
        return;
      }
      const problem = error instanceof ProblemError ? error : storageProblem(error);
      if (problem === null) log.error("request failed", { error });
      if (res.headersSent) {
        res.destroy();
        return;
      }
      // Any unread body would otherwise be taken for the next request on this connection.
      if (!req.complete) res.setHeader("Connection", "close");
      sendProblem(
        res,
        problem ?? new ProblemError(500, "internal_error", "Something went wrong on the server."),
      );
    }
  }

  const server = createServer({ requireHostHeader: true, maxHeaderSize: 16 * 1024 }, (req, res) => {
    const inbound = req.headers["x-request-id"];
    const requestId =
      typeof inbound === "string" && REQUEST_ID.test(inbound) ? inbound : randomUUID();
    void requestContext.run({ requestId }, () => handle(req, res, requestId));
  });
  server.headersTimeout = 20_000;
  // Also covers how long a batch can take to arrive. It doesn't apply to the event stream's response.
  server.requestTimeout = 300_000;
  server.keepAliveTimeout = 5000;
  server.maxHeadersCount = 64;

  return {
    server,
    store,
    processor,
    metrics,

    /** @returns {Promise<import("node:net").AddressInfo>} */
    async listen() {
      server.listen(config.port, config.host);
      await once(server, "listening");
      return /** @type {import("node:net").AddressInfo} */ (server.address());
    },

    /**
     * Stops taking requests, lets the ones in progress finish, then stops the processor and closes
     * the database.
     *
     * @returns {Promise<void>}
     */
    close() {
      closing ??= (async () => {
        draining = true;
        // A response still to come would otherwise leave its connection open, waiting for more.
        for (const res of inFlight) {
          if (!res.headersSent) res.setHeader("Connection", "close");
        }
        shutdown.abort();
        const closed = new Promise((resolve) => {
          server.close(resolve);
        });
        server.closeIdleConnections();
        const deadline = setTimeout(() => server.closeAllConnections(), config.shutdownMs);
        await closed;
        clearTimeout(deadline);
        await processor.stop();
        eventLoopDelay.disable();
        store.close();
      })();
      return closing;
    },
  };
}
