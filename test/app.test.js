/** The API, through real sockets and a real processor thread. */

import { once } from "node:events";
import { connect } from "node:net";
import { request } from "node:http";
import { DatabaseSync } from "node:sqlite";

import { describe, expect, it, vi } from "vitest";

import {
  API_KEY,
  AUTH,
  CE_JSON,
  event,
  eventually,
  NDJSON,
  onCleanup,
  openStream,
  startApp,
} from "./support.js";

const RULE = { name: "busy", match: { type: "order.*" }, window_seconds: 3600, threshold: 2 };

/** @param {Response} response */
const json = (response) => /** @type {Promise<any>} */ (response.json());

/** @param {Record<string, unknown>[]} events */
const ndjson = (events) => `${events.map((one) => JSON.stringify(one)).join("\n")}\n`;

/**
 * Sends a body in pieces, with no Content-Length, and returns the response.
 *
 * @param {string} base
 * @param {string} path
 * @param {Record<string, string>} headers
 * @param {AsyncIterable<string | Buffer> | Iterable<string | Buffer>} pieces
 * @returns {Promise<{ status: number | undefined, headers: import("node:http").IncomingHttpHeaders, body: string }>}
 */
function sendChunked(base, path, headers, pieces) {
  return new Promise((resolve, reject) => {
    const req = request(base + path, { method: "POST", headers }, (res) => {
      let body = "";
      res.setEncoding("utf8");
      res.on("data", (text) => (body += text));
      res.on("end", () => resolve({ status: res.statusCode, headers: res.headers, body }));
    });
    req.on("error", reject);
    void (async () => {
      for await (const piece of pieces) {
        if (req.destroyed) return;
        if (!req.write(piece)) await new Promise((done) => req.once("drain", done));
      }
      req.end();
    })();
  });
}

describe("who can use it", () => {
  it("leaves health checks open", async () => {
    const { base } = await startApp();
    expect(await json(await fetch(`${base}/healthz`))).toEqual({ status: "ok" });
    const ready = await eventually(async () => {
      const response = await fetch(`${base}/readyz`);
      return response.status === 200 && response;
    });
    expect(await json(ready)).toEqual({ status: "ready" });
  });

  it.each([
    ["GET", "/v1/events"],
    ["POST", "/v1/events"],
    ["POST", "/v1/events/batch"],
    ["GET", "/v1/events/1"],
    ["GET", "/v1/stream"],
    ["GET", "/v1/rules"],
    ["POST", "/v1/rules"],
    ["DELETE", "/v1/rules/1"],
    ["GET", "/metrics"],
    ["GET", "/no/such/path"],
  ])("requires the key for %s %s", async (method, path) => {
    const { base } = await startApp();
    const response = await fetch(base + path, { method });
    expect(response.status).toBe(401);
    expect(response.headers.get("www-authenticate")).toContain("Bearer");
    expect(response.headers.get("content-type")).toBe("application/problem+json");
    expect(await json(response)).toMatchObject({ status: 401, code: "unauthorized" });
  });

  it.each([
    ["a wrong key", `Bearer ${"x".repeat(API_KEY.length)}`],
    ["a prefix of the key", `Bearer ${API_KEY.slice(0, -1)}`],
    ["the key with more on the end", `Bearer ${API_KEY}x`],
    ["another scheme", `Basic ${API_KEY}`],
    ["an empty key", "Bearer "],
  ])("refuses %s", async (_name, authorization) => {
    const { base } = await startApp();
    const response = await fetch(`${base}/v1/events`, { headers: { authorization } });
    expect(response.status).toBe(401);
  });

  it("treats the scheme's name as case-insensitive, as RFC 9110 says", async () => {
    const { base } = await startApp();
    const response = await fetch(`${base}/v1/events`, {
      headers: { authorization: `bearer ${API_KEY}` },
    });
    expect(response.status).toBe(200);
  });

  it("never logs the key or an event's contents", async () => {
    const { post, lines, api } = await startApp();
    await post(event({ data: { secret: "hunter2" } }));
    await post('{"password":"hunter2"');
    await api("/v1/events");
    const text = lines.join("\n");
    expect(text).toContain('"route":"/v1/events"');
    expect(text).not.toContain(API_KEY);
    expect(text).not.toContain("hunter2");
  });
});

describe("routing", () => {
  it("says which methods a path supports", async () => {
    const { api } = await startApp();
    const response = await api("/v1/rules/1", { method: "PUT" });
    expect(response.status).toBe(405);
    expect(response.headers.get("allow")).toBe("GET, DELETE");
  });

  it.each(["/nope", "/v1/events/abc", "/v1/events/%31", "/v1/events/1/", "//v1/events"])(
    "returns 404 for %s",
    async (path) => {
      const { api } = await startApp();
      const response = await api(path);
      expect(response.status).toBe(404);
      expect((await json(response)).type).toBe("urn:eventflow:problem:not_found");
    },
  );

  it("answers HEAD on health checks only, as a stream couldn't honour it", async () => {
    const { base, api } = await startApp();
    const health = await fetch(`${base}/healthz`, { method: "HEAD" });
    expect(health.status).toBe(200);
    expect(await health.text()).toBe("");
    expect((await fetch(`${base}/v1/events`, { method: "HEAD" })).status).toBe(401);
    expect((await api("/v1/stream", { method: "HEAD" })).status).toBe(405);
  });

  it("sets the safety headers on everything", async () => {
    const { base } = await startApp();
    const response = await fetch(`${base}/healthz`);
    expect(response.headers.get("x-content-type-options")).toBe("nosniff");
    expect(response.headers.get("cache-control")).toBe("no-store");
  });

  it("keeps a good request ID, and replaces a bad one", async () => {
    const { base, lines } = await startApp();
    const good = await fetch(`${base}/healthz`, { headers: { "x-request-id": "abc-123" } });
    expect(good.headers.get("x-request-id")).toBe("abc-123");
    const bad = await fetch(`${base}/healthz`, { headers: { "x-request-id": "bad id\t{}" } });
    expect(bad.headers.get("x-request-id")).toMatch(/^[0-9a-f-]{36}$/);
    await eventually(() => lines.some((line) => line.includes('"request_id":"abc-123"')));
  });

  it.each(["?nope=1", "?limit=1", "?after=1"])(
    "refuses an unknown parameter: %s",
    async (query) => {
      const { base } = await startApp();
      const response = await fetch(`${base}/v1/events${query}`, {
        method: "POST",
        headers: CE_JSON,
        body: JSON.stringify(event()),
      });
      expect(response.status).toBe(400);
      expect((await json(response)).code).toBe("invalid_query");
    },
  );

  it("doesn't reflect a Host header anywhere", async () => {
    const { post } = await startApp();
    const response = await post(event());
    expect(response.headers.get("location")).toMatch(/^\/v1\/events\/\d+$/);
  });
});

describe("sending one event", () => {
  it("stores it, and says where", async () => {
    const { post, api } = await startApp();
    const response = await post(event({ id: "a" }));
    expect(response.status).toBe(202);
    expect(await json(response)).toEqual({ seq: 1, duplicate: false });
    expect(response.headers.get("location")).toBe("/v1/events/1");
    const stored = await json(await api("/v1/events/1"));
    expect(stored).toMatchObject({ seq: 1, dead_letter: null, event: { id: "a" } });
    expect(stored.received_at).toMatch(/^\d{4}-\d{2}-\d{2}T/);
  });

  it("gives a number back exactly as it came in", async () => {
    const { post, api } = await startApp();
    await post(
      `{"specversion":"1.0","id":"1","source":"/s","type":"t","data":{"n":12345678901234567890,"d":1.10}}`,
    );
    const text = await (await api("/v1/events/1")).text();
    expect(text).toContain('"n":12345678901234567890');
    expect(text).toContain('"d":1.10');
    const list = await (await api("/v1/events")).text();
    expect(list).toContain('"n":12345678901234567890');
  });

  it("is safe to send twice", async () => {
    const { post } = await startApp();
    const body = event();
    await post(body);
    const again = await post(body);
    expect(again.status).toBe(200);
    expect(await json(again)).toEqual({ seq: 1, duplicate: true });
  });

  it("refuses a different event with the same ID", async () => {
    const { post } = await startApp();
    await post(event({ id: "1", data: { a: 1 } }));
    const response = await post(event({ id: "1", data: { a: 2 } }));
    expect(response.status).toBe(409);
    expect(await json(response)).toMatchObject({ code: "id_conflict", seq: 1 });
  });

  it("refuses a different number with the same ID, even if they'd round to the same value", async () => {
    const { post } = await startApp();
    /** @param {string} number */
    const body = (number) =>
      `{"specversion":"1.0","id":"n","source":"/s","type":"t","data":{"n":${number}}}`;
    expect((await post(body("12345678901234567890"))).status).toBe(202);
    expect((await post(body("12345678901234567890"))).status).toBe(200);
    const response = await post(body("12345678901234567891"));
    expect(response.status).toBe(409);
    expect((await json(response)).code).toBe("id_conflict");
  });

  it("refuses repeated keys, which could show a consumer a forged trigger", async () => {
    const { post, api } = await startApp();
    const response = await post(
      '{"specversion":"1.0","id":"a","source":"/s","type":"eventflow.rule.triggered","type":"t"}',
    );
    expect(response.status).toBe(422);
    expect((await json(await api("/v1/events"))).head).toBe(0);
  });

  it("marks it as processed once the processor reaches it", async () => {
    const { post, api } = await startApp();
    await post(event());
    await eventually(async () => (await json(await api("/v1/events/1"))).processed === true);
  });

  it.each([
    ["no type", undefined],
    ["plain text", "text/plain"],
    ["form data", "application/x-www-form-urlencoded"],
    ["another charset", "application/json; charset=latin1"],
  ])("refuses %s", async (_name, contentType) => {
    const { base } = await startApp();
    const response = await fetch(`${base}/v1/events`, {
      method: "POST",
      headers: { ...AUTH, ...(contentType === undefined ? {} : { "content-type": contentType }) },
      body: new TextEncoder().encode(JSON.stringify(event())),
    });
    expect(response.status).toBe(415);
  });

  it.each([
    ["application/json"],
    ["application/json; charset=utf-8"],
    ['application/cloudevents+json; charset="UTF-8"'],
  ])("accepts %s", async (contentType) => {
    const { base } = await startApp();
    const response = await fetch(`${base}/v1/events`, {
      method: "POST",
      headers: { ...AUTH, "content-type": contentType },
      body: JSON.stringify(event()),
    });
    expect(response.status).toBe(202);
  });

  it("explains what's wrong with an invalid event", async () => {
    const { post } = await startApp();
    const response = await post(event({ id: "" }));
    expect(response.status).toBe(422);
    expect(await json(response)).toMatchObject({
      type: "urn:eventflow:problem:invalid_event",
      title: "Unprocessable Content",
      code: "invalid_event",
      errors: [{ field: "id" }],
    });
  });

  it("refuses malformed JSON", async () => {
    const { post } = await startApp();
    const response = await post("{nope");
    expect(response.status).toBe(400);
    expect((await json(response)).code).toBe("invalid_json");
  });

  it("refuses a large body it's told about without reading it, and closes", async () => {
    const { base } = await startApp({ maxEventBytes: 65536 });
    const response = await fetch(`${base}/v1/events`, {
      method: "POST",
      headers: CE_JSON,
      body: "x".repeat(65537),
    });
    expect(response.status).toBe(413);
    expect((await json(response)).code).toBe("body_too_large");
  });

  it("stops reading a large body it wasn't told about, and can still answer", async () => {
    const { base } = await startApp({ maxEventBytes: 65536 });
    const piece = Buffer.alloc(16 * 1024, 0x78);
    let sent = 0;
    function* pieces() {
      for (; sent < 200; sent += 1) yield piece;
    }
    const response = await sendChunked(base, "/v1/events", CE_JSON, pieces()).catch(
      (/** @type {Error} */ error) => error,
    );
    if (response instanceof Error) {
      // The server closed while the client was still writing, which a client can see this way.
      expect(sent).toBeLessThan(200);
    } else {
      expect(response.status).toBe(413);
      expect(response.headers.connection).toBe("close");
    }
  });

  it("accepts an event right at the limit", async () => {
    const { post } = await startApp({ maxEventBytes: 65536 });
    const base = JSON.stringify(event({ data: "" }));
    const body = JSON.stringify(event({ data: "x".repeat(65536 - base.length) }));
    expect(Buffer.byteLength(body)).toBe(65536);
    expect((await post(body)).status).toBe(202);
  });
});

describe("reading events", () => {
  it("pages through the log", async () => {
    const { post, api } = await startApp();
    for (let index = 0; index < 3; index += 1) await post(event({ type: index === 1 ? "b" : "a" }));
    const first = await json(await api("/v1/events?limit=2"));
    expect(first.events.map((/** @type {any} */ row) => row.seq)).toEqual([1, 2]);
    expect(first).toMatchObject({ next_after: 2, head: 3 });
    const second = await json(await api("/v1/events?after=2&limit=2"));
    expect(second.events.map((/** @type {any} */ row) => row.seq)).toEqual([3]);
    const empty = await json(await api("/v1/events?after=3"));
    expect(empty).toMatchObject({ events: [], next_after: 3, head: 3 });
    const byType = await json(await api("/v1/events?type=b"));
    expect(byType.events.map((/** @type {any} */ row) => row.seq)).toEqual([2]);
  });

  it.each([
    "after=-1",
    "after=abc",
    "after=",
    "after=１",
    "after=1e3",
    "limit=0",
    "limit=1001",
    "limit=x",
    "after=1&after=2",
    "nope=1",
  ])("refuses %s", async (query) => {
    const { api } = await startApp();
    const response = await api(`/v1/events?${query}`);
    expect(response.status).toBe(400);
    expect((await json(response)).code).toBe("invalid_query");
  });

  it("limits a page by size, and the rest can be read from where it stopped", async () => {
    const { base, api } = await startApp();
    const big = "x".repeat(250_000);
    const count = 30;
    await fetch(`${base}/v1/events/batch`, {
      method: "POST",
      headers: NDJSON,
      body: ndjson(Array.from({ length: count }, () => event({ data: big }))),
    });
    const first = await api("/v1/events?limit=1000");
    const text = await first.text();
    expect(text.length).toBeLessThan(5 * 1024 * 1024);
    const page = JSON.parse(text);
    expect(page.events.length).toBeLessThan(count);
    expect(page.next_after).toBe(page.events.at(-1).seq);
    let seen = page.events.length;
    let after = page.next_after;
    for (;;) {
      const next = await json(await api(`/v1/events?limit=1000&after=${after}`));
      if (next.events.length === 0) break;
      seen += next.events.length;
      after = next.next_after;
    }
    expect(seen).toBe(count);
  });

  it.each(["/v1/events/01", "/v1/events/0001", "/v1/rules/01"])(
    "has one path per resource, so %s isn't one",
    async (path) => {
      const { post, api, createRule } = await startApp();
      await post(event());
      await createRule(RULE);
      expect((await api(path)).status).toBe(404);
    },
  );

  it("returns 404 for an event that isn't there", async () => {
    const { api } = await startApp();
    const response = await api("/v1/events/9");
    expect(response.status).toBe(404);
    expect((await json(response)).code).toBe("event_not_found");
  });
});

describe("sending a batch", () => {
  it("takes good lines and reports bad ones by line number", async () => {
    const { base, api } = await startApp();
    const good = event({ id: "good" });
    const body = [
      JSON.stringify(good),
      "{nope",
      "",
      JSON.stringify(event({ id: "" })),
      JSON.stringify(good),
      JSON.stringify(event({ id: "good", data: { other: 1 } })),
      JSON.stringify(event({ id: "last" })),
    ].join("\r\n");
    const response = await fetch(`${base}/v1/events/batch`, {
      method: "POST",
      headers: NDJSON,
      body,
    });
    expect(response.status).toBe(200);
    const summary = await json(response);
    expect(summary).toMatchObject({
      accepted: 2,
      duplicates: 1,
      rejected: 3,
      first_seq: 1,
      last_seq: 2,
      errors_truncated: false,
    });
    expect(summary.errors).toMatchObject([
      { line: 2, code: "invalid_json" },
      { line: 4, code: "invalid_event", errors: [{ field: "id" }] },
      { line: 6, code: "id_conflict" },
    ]);
    expect((await json(await api("/v1/events"))).head).toBe(2);
  });

  it("is safe to send again, so a failed batch can just be retried", async () => {
    const { base } = await startApp();
    const body = ndjson([event(), event()]);
    const send = () => fetch(`${base}/v1/events/batch`, { method: "POST", headers: NDJSON, body });
    await send();
    expect(await json(await send())).toMatchObject({ accepted: 0, duplicates: 2 });
  });

  it("handles a batch over several commits, sent in small pieces", async () => {
    const { base, api, app } = await startApp();
    const body = ndjson(Array.from({ length: 1205 }, (_, index) => event({ id: String(index) })));
    function* pieces() {
      for (let at = 0; at < body.length; at += 1000) yield body.slice(at, at + 1000);
    }
    const response = await sendChunked(base, "/v1/events/batch", NDJSON, pieces());
    expect(JSON.parse(response.body)).toMatchObject({
      accepted: 1205,
      rejected: 0,
      last_seq: 1205,
    });
    expect((await json(await api("/v1/events?after=1204"))).events[0].event.id).toBe("1204");
    await eventually(() => app.store.checkpoint() === 1205);
  });

  it("commits by size too, so large events don't pile up in memory", async () => {
    const { base, app } = await startApp();
    const big = "x".repeat(200_000);
    const body = ndjson(Array.from({ length: 25 }, () => event({ data: big })));
    const spy = vi.spyOn(app.store, "appendMany");
    const response = await fetch(`${base}/v1/events/batch`, {
      method: "POST",
      headers: NDJSON,
      body,
    });
    expect((await json(response)).accepted).toBe(25);
    expect(spy.mock.calls.length).toBeGreaterThan(1);
  });

  it("refuses a line that's too large, and carries on", async () => {
    const { base } = await startApp({ maxEventBytes: 65536 });
    const body = `${"x".repeat(70_000)}\n${JSON.stringify(event())}\n`;
    const response = await fetch(`${base}/v1/events/batch`, {
      method: "POST",
      headers: NDJSON,
      body,
    });
    expect(await json(response)).toMatchObject({
      accepted: 1,
      rejected: 1,
      errors: [{ line: 1, code: "event_too_large" }],
    });
  });

  it("refuses a line one byte over the limit, even with no room for a carriage return", async () => {
    const { base } = await startApp({ maxEventBytes: 65536 });
    const body = `${"x".repeat(65537)}\n`;
    const response = await fetch(`${base}/v1/events/batch`, {
      method: "POST",
      headers: NDJSON,
      body,
    });
    expect((await json(response)).errors[0].code).toBe("event_too_large");
  });

  it("only reports the first hundred errors", async () => {
    const { base } = await startApp();
    const response = await fetch(`${base}/v1/events/batch`, {
      method: "POST",
      headers: NDJSON,
      body: "{\n".repeat(150),
    });
    const summary = await json(response);
    expect(summary).toMatchObject({ rejected: 150, errors_truncated: true });
    expect(summary.errors).toHaveLength(100);
  });

  it("refuses a body it's told is too large before reading it", async () => {
    const { base } = await startApp({ maxEventBytes: 65536, maxBatchBytes: 65536 });
    const response = await fetch(`${base}/v1/events/batch`, {
      method: "POST",
      headers: NDJSON,
      body: "x".repeat(65537),
    });
    expect(response.status).toBe(413);
    expect((await json(response)).code).toBe("batch_too_large");
  });

  it("keeps what came before the limit, and says so", async () => {
    const { base, api } = await startApp({ maxEventBytes: 65536, maxBatchBytes: 65536 });
    const line = `${JSON.stringify(event())}\n`;
    function* pieces() {
      yield line;
      // Without an event loop turn between them, these could arrive as one chunk.
      yield "x".repeat(70_000);
    }
    const response = await sendChunked(base, "/v1/events/batch", NDJSON, pieces());
    expect(response.status).toBe(413);
    expect(JSON.parse(response.body)).toMatchObject({
      code: "batch_too_large",
      accepted: 1,
      first_seq: 1,
    });
    expect((await json(await api("/v1/events"))).head).toBe(1);
  });

  it("refuses the wrong content type", async () => {
    const { base } = await startApp();
    const response = await fetch(`${base}/v1/events/batch`, {
      method: "POST",
      headers: CE_JSON,
      body: "[]",
    });
    expect(response.status).toBe(415);
  });

  it("survives a client that goes away part way", async () => {
    const { base, api, lines } = await startApp();
    await new Promise((resolve) => {
      const req = request(`${base}/v1/events/batch`, { method: "POST", headers: NDJSON });
      req.on("error", () => resolve(undefined));
      req.on("close", () => resolve(undefined));
      req.write(`${JSON.stringify(event())}\n`, () => {
        setTimeout(() => req.destroy(), 20);
      });
    });
    await eventually(() => lines.some((line) => line.includes("the client went away")));
    expect((await api("/healthz")).status).toBe(200);
  });
});

describe("the event stream", () => {
  it("replays from a position, then delivers new events as they arrive", async () => {
    const { base, post } = await startApp();
    await post(event({ id: "old" }));
    const { frames, res } = await openStream(`${base}/v1/stream?after=0`);
    expect(res.statusCode).toBe(200);
    expect(res.headers["content-type"]).toBe("text/event-stream");
    await eventually(() => frames.some((frame) => frame.data?.event.id === "old"));
    await post(event({ id: "new" }));
    await eventually(() => frames.some((frame) => frame.data?.event.id === "new"));
    const delivered = frames.filter((frame) => frame.id !== undefined);
    expect(delivered.map((frame) => frame.id)).toEqual(["1", "2"]);
    expect(frames[0]?.retry).toBe("2000");
  });

  it("starts from now by default", async () => {
    const { base, post } = await startApp();
    await post(event({ id: "old" }));
    const { frames } = await openStream(`${base}/v1/stream`);
    await post(event({ id: "new" }));
    await eventually(() => frames.some((frame) => frame.data?.event.id === "new"));
    expect(frames.some((frame) => frame.data?.event.id === "old")).toBe(false);
  });

  it("picks up after a reconnection from the last ID it was given", async () => {
    const { base, post } = await startApp();
    await post(event());
    await post(event({ id: "second" }));
    const { frames } = await openStream(`${base}/v1/stream?after=0`, { "last-event-id": "1" });
    await eventually(() => frames.some((frame) => frame.data?.event.id === "second"));
    expect(frames.filter((frame) => frame.id !== undefined).map((frame) => frame.id)).toEqual([
      "2",
    ]);
  });

  it("filters by type", async () => {
    const { base, post } = await startApp();
    const { frames } = await openStream(`${base}/v1/stream?type=wanted`);
    await post(event({ type: "other" }));
    await post(event({ type: "wanted", id: "yes" }));
    await eventually(() => frames.some((frame) => frame.data?.event.id === "yes"));
    expect(frames.filter((frame) => frame.id !== undefined)).toHaveLength(1);
  });

  it("delivers a batch in order, over many pages", async () => {
    const { base } = await startApp();
    const { frames } = await openStream(`${base}/v1/stream`);
    const count = 450;
    await fetch(`${base}/v1/events/batch`, {
      method: "POST",
      headers: NDJSON,
      body: ndjson(Array.from({ length: count }, () => event())),
    });
    await eventually(() => frames.filter((frame) => frame.id !== undefined).length === count);
    const ids = frames.filter((frame) => frame.id !== undefined).map((frame) => Number(frame.id));
    expect(ids).toEqual(Array.from({ length: count }, (_, index) => index + 1));
  });

  it("delivers everything when a page stops early because of its size", async () => {
    const { base } = await startApp();
    const { frames } = await openStream(`${base}/v1/stream`);
    const big = "x".repeat(250_000);
    const count = 30;
    await fetch(`${base}/v1/events/batch`, {
      method: "POST",
      headers: NDJSON,
      body: ndjson(Array.from({ length: count }, () => event({ data: big }))),
    });
    await eventually(() => frames.filter((frame) => frame.id !== undefined).length === count);
  });

  it("sends a keepalive when there's nothing to say", async () => {
    const { base } = await startApp({ heartbeatMs: 20 });
    const { frames } = await openStream(`${base}/v1/stream`);
    await eventually(() => frames.some((frame) => frame.comment === "keepalive"));
  });

  it("refuses a bad position", async () => {
    const { api } = await startApp();
    expect((await api("/v1/stream?after=x")).status).toBe(400);
    expect((await api("/v1/stream", { headers: { "last-event-id": "x" } })).status).toBe(400);
    expect((await api("/v1/stream?limit=1")).status).toBe(400);
  });

  it("limits how many can be open, and frees a place when one closes", async () => {
    const { base, api } = await startApp({ maxStreams: 1 });
    const first = await openStream(`${base}/v1/stream`);
    const refused = await api("/v1/stream");
    expect(refused.status).toBe(503);
    expect(refused.headers.get("retry-after")).toBe("5");
    expect((await json(refused)).code).toBe("too_many_streams");
    await first.close();
    await eventually(async () => {
      const metrics = await (await api("/metrics")).text();
      return metrics.includes("eventflow_streams_active 0");
    });
    const second = await openStream(`${base}/v1/stream`);
    expect(second.res.statusCode).toBe(200);
  });

  it("drops a reader that stops reading, without holding its events in memory", async () => {
    const { app, base, api, lines } = await startApp({ streamStallMs: 200 });
    const accepted = once(app.server, "connection");
    const socket = connect(Number(new URL(base).port), "127.0.0.1");
    onCleanup(() => void socket.destroy());
    await new Promise((resolve) => socket.once("connect", resolve));
    const [serverSide] = /** @type {[import("node:net").Socket]} */ (await accepted);
    socket.write(
      `GET /v1/stream?after=0 HTTP/1.1\r\nHost: test\r\nAuthorization: Bearer ${API_KEY}\r\n\r\n`,
    );
    socket.pause();
    await eventually(async () =>
      (await (await api("/metrics")).text()).includes("eventflow_streams_active 1"),
    );
    const big = "x".repeat(200_000);
    for (let round = 0; round < 60; round += 1) {
      await fetch(`${base}/v1/events/batch`, {
        method: "POST",
        headers: NDJSON,
        body: ndjson(Array.from({ length: 10 }, () => event({ data: big }))),
      });
      if (lines.some((line) => line.includes("dropped a stream"))) break;
    }
    await eventually(() => lines.some((line) => line.includes("dropped a stream")));
    await eventually(async () =>
      (await (await api("/metrics")).text()).includes("eventflow_streams_active 0"),
    );
    // The reader still isn't reading, so only destroying the connection can have closed it. Ending
    // it would leave it open, waiting to send what's queued.
    await eventually(() => serverSide.destroyed);
  });

  it("ends when the service shuts down", async () => {
    const { base, app } = await startApp();
    const { ended } = await openStream(`${base}/v1/stream`);
    await app.close();
    await ended;
  });
});

describe("rules", () => {
  it("can be created, read and deleted", async () => {
    const { api, createRule } = await startApp();
    const rule = await createRule(RULE);
    expect(rule).toMatchObject({ id: 1, name: "busy", from_seq: 0 });
    expect(await json(await api("/v1/rules/1"))).toMatchObject({ id: 1, threshold: 2 });
    expect((await json(await api("/v1/rules"))).rules).toHaveLength(1);
    expect((await api("/v1/rules/1", { method: "DELETE" })).status).toBe(204);
    expect((await api("/v1/rules/1")).status).toBe(404);
    expect((await api("/v1/rules/1", { method: "DELETE" })).status).toBe(404);
    expect((await api("/v1/rules/1/windows")).status).toBe(404);
  });

  it("sends the new rule's location", async () => {
    const { api } = await startApp();
    const response = await api("/v1/rules", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(RULE),
    });
    expect(response.status).toBe(201);
    expect(response.headers.get("location")).toBe("/v1/rules/1");
  });

  it("triggers once per window, adding an event to the log and the stream", async () => {
    const { base, post, api, createRule } = await startApp();
    await createRule(RULE);
    const { frames } = await openStream(`${base}/v1/stream?type=eventflow.rule.triggered`);
    await post(event());
    await post(event());
    await post(event());
    await eventually(() => frames.some((frame) => frame.id !== undefined));
    const [trigger] = frames.filter((frame) => frame.id !== undefined);
    expect(trigger?.data.event).toMatchObject({
      source: "urn:eventflow:rules",
      subject: "busy",
      data: { rule_id: 1, trigger_seq: 2 },
    });
    await eventually(async () => {
      const { windows } = await json(await api("/v1/rules/1/windows"));
      return windows[0]?.count === 3;
    });
    const { windows } = await json(await api("/v1/rules/1/windows?limit=1"));
    expect(windows[0]).toMatchObject({ group: null, trigger_seq: Number(trigger?.id) });
    const all = await json(await api("/v1/events?type=eventflow.rule.triggered"));
    expect(all.events).toHaveLength(1);
  });

  it("names the group when grouping", async () => {
    const { post, api, createRule } = await startApp();
    await createRule({ ...RULE, group_by: "subject", threshold: 1 });
    await post(event({ subject: "alice" }));
    await eventually(async () => {
      const { windows } = await json(await api("/v1/rules/1/windows"));
      return windows[0]?.group === "alice";
    });
  });

  it.each([
    ["invalid JSON", "{nope", 400, "invalid_json"],
    ["bytes that aren't UTF-8", Buffer.from([0xff]), 400, "invalid_json"],
    ["an array", "[]", 422, "invalid_rule"],
    ["a bad rule", JSON.stringify({ ...RULE, threshold: 0 }), 422, "invalid_rule"],
  ])("refuses %s", async (_name, body, status, code) => {
    const { api } = await startApp();
    const response = await api("/v1/rules", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body,
    });
    expect(response.status).toBe(status);
    expect((await json(response)).code).toBe(code);
  });

  it("refuses a repeated name and too many rules", async () => {
    const { api, createRule } = await startApp({ maxRules: 1 });
    await createRule(RULE);
    /** @param {Record<string, unknown>} body */
    const create = (body) =>
      api("/v1/rules", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify(body),
      });
    expect((await json(await create(RULE))).code).toBe("too_many_rules");
    await api("/v1/rules/1", { method: "DELETE" });
    await createRule(RULE);
    expect(await create({ ...RULE })).toMatchObject({ status: 409 });
  });

  it("names a repeated rule", async () => {
    const { api, createRule } = await startApp();
    await createRule(RULE);
    const response = await api("/v1/rules", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(RULE),
    });
    expect((await json(response)).code).toBe("rule_exists");
  });
});

describe("metrics", () => {
  it("reports what happened, in Prometheus's format", async () => {
    const { post, base, api } = await startApp();
    const body = event();
    await post(body);
    await post(body);
    await post("{nope");
    await post(event({ id: body.id, data: { other: 1 } }));
    await fetch(`${base}/v1/events/batch`, { method: "POST", headers: NDJSON, body: "{\n" });
    await eventually(async () =>
      (await (await api("/metrics")).text()).includes(
        'eventflow_http_requests_total{route="/v1/events/batch",status="200"} 1',
      ),
    );
    const response = await api("/metrics");
    expect(response.headers.get("content-type")).toContain("text/plain; version=0.0.4");
    const text = await response.text();
    expect(text).toContain("eventflow_events_accepted_total 1");
    expect(text).toContain("eventflow_events_duplicate_total 1");
    expect(text).toContain('eventflow_events_rejected_total{reason="id_conflict"} 1');
    expect(text).toContain('eventflow_events_rejected_total{reason="invalid_json"} 1');
    expect(text).toContain("eventflow_log_head 1");
    expect(text).toContain("# TYPE eventflow_event_loop_delay_p99_seconds gauge");
    expect(text).toMatch(/eventflow_processor_lag_events \d+/);
  });

  it("starts every counter at zero", async () => {
    const { api } = await startApp();
    const text = await (await api("/metrics")).text();
    expect(text).toContain("eventflow_events_accepted_total 0");
  });
});

describe("when things go wrong", () => {
  it("hides an unexpected error from the caller, and logs it", async () => {
    const { app, api, lines } = await startApp();
    vi.spyOn(app.store, "readEvents").mockImplementation(() => {
      throw new Error("secret internal detail");
    });
    const response = await api("/v1/events");
    expect(response.status).toBe(500);
    const text = await response.text();
    expect(text).toContain("internal_error");
    expect(text).not.toContain("secret internal detail");
    expect(lines.some((line) => line.includes("secret internal detail"))).toBe(true);
    vi.restoreAllMocks();
  });

  it("asks the caller to retry when the database stays locked", async () => {
    const { dbPath, post, api } = await startApp();
    await post(event());
    const blocker = new DatabaseSync(dbPath);
    onCleanup(() => blocker.close());
    blocker.exec("BEGIN IMMEDIATE");
    const response = await post(event());
    blocker.exec("ROLLBACK");
    expect(response.status).toBe(503);
    expect(response.headers.get("retry-after")).toBe("1");
    expect((await json(response)).code).toBe("busy");
    expect((await post(event())).status).toBe(202);
    expect((await json(await api("/v1/events"))).head).toBe(2);
  });

  it("says so when the disk is full", async () => {
    const { app, post } = await startApp();
    vi.spyOn(app.store, "appendMany").mockImplementation(() => {
      throw Object.assign(new Error("full"), { code: "ERR_SQLITE_ERROR", errcode: 13 });
    });
    const response = await post(event());
    expect(response.status).toBe(503);
    expect((await json(response)).code).toBe("storage_full");
    vi.restoreAllMocks();
  });

  it("treats any other database error as a server error", async () => {
    const { app, post } = await startApp();
    vi.spyOn(app.store, "appendMany").mockImplementation(() => {
      throw Object.assign(new Error("corrupt"), { code: "ERR_SQLITE_ERROR", errcode: 11 });
    });
    expect((await post(event())).status).toBe(500);
    vi.restoreAllMocks();
  });

  it("cuts the connection if it fails after the response has started", async () => {
    const { app, base, lines } = await startApp();
    const { ended, res } = await openStream(`${base}/v1/stream`);
    const spy = vi.spyOn(app.store, "readEvents").mockImplementation(() => {
      throw new Error("broke mid-stream");
    });
    await fetch(`${base}/v1/events`, {
      method: "POST",
      headers: CE_JSON,
      body: JSON.stringify(event()),
    });
    await ended;
    spy.mockRestore();
    expect(lines.some((line) => line.includes("broke mid-stream"))).toBe(true);
    // A clean end would tell the reader it had everything.
    expect(res.complete).toBe(false);
  });

  it("reports the processor as down while it's restarting", async () => {
    const { base } = await startApp(
      {},
      { workerUrl: new URL("./fixtures/crash-worker.js", import.meta.url) },
    );
    const response = await eventually(async () => {
      const ready = await fetch(`${base}/readyz`);
      return ready.status === 503 && ready;
    });
    expect(await json(response)).toEqual({ status: "processor_down" });
    expect((await fetch(`${base}/healthz`)).status).toBe(200);
  });
});

describe("shutting down", () => {
  it("lets a request in progress finish, and then closes everything", async () => {
    const { base, app } = await startApp();
    /** @type {() => void} */
    let release = () => undefined;
    const gate = new Promise((resolve) => (release = () => resolve(undefined)));
    async function* pieces() {
      yield `${JSON.stringify(event({ id: "first" }))}\n`;
      await gate;
      yield `${JSON.stringify(event({ id: "second" }))}\n`;
    }
    const pending = sendChunked(base, "/v1/events/batch", NDJSON, pieces());
    await eventually(() => app.store.head() === 0 && app.server.listening);
    await new Promise((resolve) => setTimeout(resolve, 50));
    const closing = app.close();
    expect(app.close()).toBe(closing);
    release();
    const response = await pending;
    expect(response.status).toBe(200);
    expect(response.headers.connection).toBe("close");
    expect(JSON.parse(response.body).accepted).toBe(2);
    await closing;
    await expect(fetch(`${base}/healthz`)).rejects.toThrow();
  });

  it("doesn't wait for ever on a client that never finishes", async () => {
    const { base, app } = await startApp({ shutdownMs: 50 });
    const req = request(`${base}/v1/events/batch`, { method: "POST", headers: NDJSON });
    req.on("error", () => undefined);
    onCleanup(() => void req.destroy());
    await new Promise((resolve) => req.write("{}\n", () => resolve(undefined)));
    await new Promise((resolve) => setTimeout(resolve, 20));
    const started = Date.now();
    await app.close();
    expect(Date.now() - started).toBeLessThan(5000);
  });

  it("says it's draining, to a request that was already on its way, and closes after it", async () => {
    const { base, app } = await startApp();
    const socket = connect(Number(new URL(base).port), "127.0.0.1");
    onCleanup(() => void socket.destroy());
    await new Promise((resolve) => socket.once("connect", resolve));
    socket.setEncoding("utf8");
    let received = "";
    socket.on("data", (/** @type {string} */ text) => (received += text));
    socket.write("GET /readyz HTTP/1.1\r\nHo");
    await new Promise((resolve) => setTimeout(resolve, 50));
    const closing = app.close();
    socket.write("st: test\r\n\r\n");
    await eventually(() => received.includes("draining"));
    expect(received).toContain("503");
    expect(received.toLowerCase()).toContain("connection: close");
    await closing;
  });
});
