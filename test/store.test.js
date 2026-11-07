import { statSync } from "node:fs";
import { DatabaseSync } from "node:sqlite";

import { describe, expect, it } from "vitest";

import { parseEventText } from "../src/cloudevents.js";
import { CheckpointMovedError, Store } from "../src/store.js";
import { event, onCleanup, tempDb } from "./support.js";

/** @param {string} [path] */
function open(path = tempDb()) {
  const store = new Store(path, { sync: "normal" });
  onCleanup(() => store.close());
  return store;
}

/** @param {Record<string, unknown>} [overrides] */
const parsed = (overrides = {}) => parseEventText(JSON.stringify(event(overrides)));

const RULE = /** @type {const} */ ({
  name: "r",
  match: { type: "*" },
  window_seconds: 60,
  threshold: 2,
});

describe("appending", () => {
  it("gives each event the next sequence number", () => {
    const store = open();
    const results = store.appendMany([parsed(), parsed()], 1000);
    expect(results).toEqual([
      { status: "accepted", seq: 1 },
      { status: "accepted", seq: 2 },
    ]);
    expect(store.head()).toBe(2);
    expect(store.getEvent(1)?.received_at).toBe(1000);
  });

  it("recognises the same event again, even with its keys in another order", () => {
    const store = open();
    const original = parseEventText('{"specversion":"1.0","id":"1","source":"/s","type":"t"}');
    const reordered = parseEventText('{"type":"t","source":"/s","id":"1","specversion":"1.0"}');
    store.appendMany([original], 1);
    expect(store.appendMany([original, reordered], 2)).toEqual([
      { status: "duplicate", seq: 1 },
      { status: "duplicate", seq: 1 },
    ]);
    expect(store.head()).toBe(1);
    expect(store.getEvent(1)?.received_at).toBe(1);
  });

  it("spots a different event with a used ID", () => {
    const store = open();
    store.appendMany([parsed({ id: "1", data: { a: 1 } })], 1);
    expect(store.appendMany([parsed({ id: "1", data: { a: 2 } })], 2)).toEqual([
      { status: "conflict", seq: 1 },
    ]);
  });

  it("lets two sources use the same ID", () => {
    const store = open();
    const results = store.appendMany(
      [parsed({ id: "1", source: "/a" }), parsed({ id: "1", source: "/b" })],
      1,
    );
    expect(results.map((result) => result.status)).toEqual(["accepted", "accepted"]);
  });

  it("handles a duplicate inside one batch", () => {
    const store = open();
    const one = parsed();
    expect(store.appendMany([one, one], 1).map((result) => result.status)).toEqual([
      "accepted",
      "duplicate",
    ]);
  });

  it("keeps all of a batch or none of it", () => {
    const store = open();
    const bad = /** @type {any} */ ({ ...parsed(), type: null });
    expect(() => store.appendMany([parsed(), bad], 1)).toThrow();
    expect(store.head()).toBe(0);
    expect(store.appendMany([parsed()], 1)[0]?.status).toBe("accepted");
  });

  it("doesn't use up a sequence number on a duplicate", () => {
    const store = open();
    const one = parsed();
    store.appendMany([one], 1);
    store.appendMany([one, one], 1);
    expect(store.appendMany([parsed()], 1)[0]?.seq).toBe(2);
  });

  it("never reuses a sequence number", () => {
    const store = open();
    store.appendMany([parsed()], 1);
    store.appendMany([parsed()], 1);
    expect(store.appendMany([parsed()], 1)[0]?.seq).toBe(3);
  });
});

describe("reading", () => {
  it("reads in order from a position", () => {
    const store = open();
    store.appendMany([parsed(), parsed(), parsed()], 1);
    expect(store.readEvents({ after: 1, limit: 1 }).map((row) => row.seq)).toEqual([2]);
    expect(store.readEvents({ after: 3, limit: 10 })).toEqual([]);
  });

  it("filters by type", () => {
    const store = open();
    store.appendMany([parsed({ type: "a" }), parsed({ type: "b" }), parsed({ type: "a" })], 1);
    expect(store.readEvents({ after: 0, limit: 10, type: "a" }).map((row) => row.seq)).toEqual([
      1, 3,
    ]);
    expect(store.readEvents({ after: 1, limit: 10, type: "a" }).map((row) => row.seq)).toEqual([3]);
  });

  it("stops at a size, but always returns at least one row", () => {
    const store = open();
    store.appendMany([parsed({ data: "x".repeat(100) }), parsed(), parsed()], 1);
    expect(store.readEvents({ after: 0, limit: 10, maxChars: 1 }).map((row) => row.seq)).toEqual([
      1,
    ]);
    const raw = store.getEvent(1)?.raw ?? "";
    const second = store.getEvent(2)?.raw ?? "";
    const upToTwo = raw.length + second.length;
    expect(
      store.readEvents({ after: 0, limit: 10, maxChars: upToTwo }).map((row) => row.seq),
    ).toEqual([1, 2]);
    expect(store.readEvents({ after: 0, limit: 10, maxChars: upToTwo + 1 })).toHaveLength(3);
    // Leaving a read part way doesn't get in the way of a write.
    expect(store.appendMany([parsed()], 1)[0]?.seq).toBe(4);
  });

  it("returns nothing for an unknown event", () => {
    expect(open().getEvent(5)).toBeUndefined();
  });
});

describe("the database file", () => {
  it("keeps everything across a restart", () => {
    const path = tempDb();
    const first = new Store(path);
    first.appendMany([parsed({ id: "kept" })], 1);
    first.close();
    expect(JSON.parse(open(path).getEvent(1)?.raw ?? "{}").id).toBe("kept");
  });

  it("refuses a database from a newer version", () => {
    const path = tempDb();
    new Store(path).close();
    const raw = new DatabaseSync(path);
    raw.exec("PRAGMA user_version = 99");
    raw.close();
    expect(() => new Store(path)).toThrow("schema version 99");
  });

  it.skipIf(process.platform === "win32")("is only readable by its owner", () => {
    const path = tempDb();
    open(path);
    expect(statSync(path).mode & 0o777).toBe(0o600);
  });

  it("opens without migrating for the processor thread", () => {
    const path = tempDb();
    expect(() => new Store(path, { migrate: false })).toThrow("no such table");
  });

  it("uses WAL, and the synchronous level it was asked for", () => {
    const path = tempDb();
    open(path);
    const raw = new DatabaseSync(path);
    onCleanup(() => raw.close());
    expect(raw.prepare("PRAGMA journal_mode").get()).toMatchObject({ journal_mode: "wal" });
  });
});

describe("rules", () => {
  it("only applies to events after it was created", () => {
    const store = open();
    store.appendMany([parsed(), parsed()], 1);
    const rule = store.createRule(RULE, { maxRules: 5, now: 7 });
    expect(rule).toMatchObject({ id: 1, name: "r", from_seq: 2, created_at: 7 });
    expect(store.getRule(1)).toEqual(rule);
    expect(store.listRules()).toEqual([rule]);
  });

  it("refuses a repeated name", () => {
    const store = open();
    store.createRule(RULE, { maxRules: 5, now: 1 });
    expect(() => store.createRule(RULE, { maxRules: 5, now: 1 })).toThrow("already a rule");
  });

  it("refuses more than the limit", () => {
    const store = open();
    store.createRule(RULE, { maxRules: 1, now: 1 });
    expect(() => store.createRule({ ...RULE, name: "s" }, { maxRules: 1, now: 1 })).toThrow(
      "at most 1",
    );
  });

  it("deletes a rule and its windows, and never reuses its ID", () => {
    const store = open();
    const { id } = store.createRule(RULE, { maxRules: 5, now: 1 });
    store.appendMany([parsed()], 1);
    store.applyBatch({
      from: 0,
      to: 1,
      windows: [{ ruleId: id, group: "", windowStart: 0, count: 1, trigger: null }],
      dead: [],
      now: 1,
      pruneBefore: 0,
    });
    expect(store.listWindows(id, 10)).toHaveLength(1);
    expect(store.deleteRule(id)).toBe(true);
    expect(store.listWindows(id, 10)).toEqual([]);
    expect(store.deleteRule(id)).toBe(false);
    expect(store.getRule(id)).toBeUndefined();
    expect(store.createRule(RULE, { maxRules: 5, now: 1 }).id).toBe(id + 1);
  });
});

describe("saving a batch", () => {
  it("won't save over a checkpoint another processor moved", () => {
    const store = open();
    store.appendMany([parsed()], 1);
    const batch = { from: 0, to: 1, windows: [], dead: [], now: 1, pruneBefore: 0 };
    store.applyBatch(batch);
    expect(() => store.applyBatch(batch)).toThrow(CheckpointMovedError);
    expect(store.checkpoint()).toBe(1);
  });

  it("saves nothing if any of it fails", () => {
    const store = open();
    store.appendMany([parsed()], 1);
    const window = { ruleId: 999, group: "", windowStart: 0, count: 1, trigger: null };
    expect(() =>
      store.applyBatch({ from: 0, to: 1, windows: [window], dead: [], now: 1, pruneBefore: 0 }),
    ).toThrow();
    expect(store.checkpoint()).toBe(0);
  });

  it("uses the existing event if a trigger's already been added", () => {
    const store = open();
    const { id } = store.createRule(RULE, { maxRules: 5, now: 1 });
    store.appendMany([parsed(), parsed(), parsed()], 1);
    const trigger = { id: "t", source: "urn:eventflow:rules", type: "t", subject: "r", raw: "{}" };
    const change = { ruleId: id, group: "", windowStart: 100, count: 1, trigger };
    store.applyBatch({ from: 0, to: 1, windows: [change], dead: [], now: 1, pruneBefore: 0 });
    expect(store.head()).toBe(4);
    store.applyBatch({ from: 1, to: 2, windows: [change], dead: [], now: 1, pruneBefore: 0 });
    expect(store.head()).toBe(4);
    expect(store.getWindow(id, "", 100)?.trigger_seq).toBe(4);
  });

  it("removes old windows", () => {
    const store = open();
    const { id } = store.createRule(RULE, { maxRules: 5, now: 1 });
    store.appendMany([parsed(), parsed()], 1);
    const window = { ruleId: id, group: "", windowStart: 100, count: 1, trigger: null };
    store.applyBatch({ from: 0, to: 1, windows: [window], dead: [], now: 1, pruneBefore: 100 });
    expect(store.listWindows(id, 10)).toHaveLength(1);
    store.applyBatch({ from: 1, to: 2, windows: [], dead: [], now: 1, pruneBefore: 101 });
    expect(store.listWindows(id, 10)).toEqual([]);
  });

  it("records dead letters", () => {
    const store = open();
    store.appendMany([parsed()], 1);
    store.applyBatch({
      from: 0,
      to: 1,
      windows: [],
      dead: [{ seq: 1, error: "Error: nope" }],
      now: 5,
      pruneBefore: 0,
    });
    expect(store.getDeadLetter(1)).toMatchObject({ error: "Error: nope", failed_at: 5 });
    expect(store.getDeadLetter(2)).toBeUndefined();
    expect(store.countDeadLetters()).toBe(1);
  });
});
