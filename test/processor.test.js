import { describe, expect, it } from "vitest";

import { parseEventText } from "../src/cloudevents.js";
import { createLogger } from "../src/log.js";
import { startProcessor } from "../src/processor.js";
import { processBatch, runProcessorLoop } from "../src/processor-core.js";
import { compileRule, TRIGGER_TYPE } from "../src/rules.js";
import { Store } from "../src/store.js";
import { event, eventually, onCleanup, tempDb } from "./support.js";

const RULE = { name: "r", match: { type: "order.*" }, window_seconds: 60, threshold: 3 };
const MINUTE = 60_000;
// Recent, as windows older than the retention period get removed.
const WINDOW = Math.floor(Date.now() / MINUTE) * MINUTE;
const T = WINDOW + 1000;

/** @param {string} [path] */
function open(path = tempDb()) {
  const store = new Store(path, { sync: "normal" });
  onCleanup(() => store.close());
  return store;
}

/**
 * @param {Store} store
 * @param {number} count
 * @param {number} receivedAt
 * @param {Record<string, unknown>} [overrides]
 */
function add(store, count, receivedAt, overrides = {}) {
  const events = Array.from({ length: count }, () =>
    parseEventText(JSON.stringify(event(overrides))),
  );
  return store.appendMany(events, receivedAt);
}

/** @param {Store} store */
const triggers = (store) =>
  store.readEvents({ after: 0, limit: 1000, type: TRIGGER_TYPE }).map((row) => JSON.parse(row.raw));

describe("applying rules to a batch", () => {
  it("has nothing to do on an empty log", () => {
    expect(processBatch(open())).toEqual({
      processed: 0,
      triggered: 0,
      deadLettered: 0,
      checkpoint: 0,
    });
  });

  it("moves the checkpoint even with no rules", () => {
    const store = open();
    add(store, 2, T);
    expect(processBatch(store)).toMatchObject({ processed: 2, checkpoint: 2 });
    expect(store.checkpoint()).toBe(2);
  });

  it("triggers once, when the count reaches the threshold", () => {
    const store = open();
    store.createRule(RULE, { maxRules: 5, now: 0 });
    add(store, 5, T);
    expect(processBatch(store)).toMatchObject({ processed: 5, triggered: 1 });
    expect(triggers(store)).toHaveLength(1);
    expect(store.listWindows(1, 10)[0]).toMatchObject({ count: 5, trigger_seq: 6 });
  });

  it("doesn't trigger below the threshold", () => {
    const store = open();
    store.createRule(RULE, { maxRules: 5, now: 0 });
    add(store, 2, T);
    expect(processBatch(store).triggered).toBe(0);
    expect(store.listWindows(1, 10)[0]).toMatchObject({ count: 2, trigger_seq: null });
  });

  it("carries counts from one batch to the next", () => {
    const store = open();
    store.createRule(RULE, { maxRules: 5, now: 0 });
    add(store, 3, T);
    expect(processBatch(store, { batchSize: 2 }).triggered).toBe(0);
    expect(processBatch(store, { batchSize: 2 }).triggered).toBe(1);
    expect(store.listWindows(1, 10)[0]?.count).toBe(3);
  });

  it("keeps windows apart", () => {
    const store = open();
    store.createRule(RULE, { maxRules: 5, now: 0 });
    add(store, 2, WINDOW + MINUTE - 1);
    add(store, 2, WINDOW + MINUTE);
    processBatch(store);
    expect(triggers(store)).toHaveLength(0);
    expect(store.listWindows(1, 10).map((window) => window.count)).toEqual([2, 2]);
    add(store, 1, WINDOW + MINUTE + 1);
    processBatch(store);
    expect(triggers(store)).toHaveLength(1);
  });

  it("counts each subject separately when grouping", () => {
    const store = open();
    store.createRule({ ...RULE, group_by: "subject" }, { maxRules: 5, now: 0 });
    add(store, 2, T, { subject: "alice" });
    add(store, 3, T, { subject: "bob" });
    add(store, 3, T);
    processBatch(store);
    const fired = triggers(store);
    expect(fired).toHaveLength(1);
    expect(fired[0].data.group).toBe("bob");
    expect(store.listWindows(1, 10).map((window) => window.group_key)).toEqual(["alice", "bob"]);
  });

  it("ignores events from before the rule existed", () => {
    const store = open();
    add(store, 5, T);
    store.createRule(RULE, { maxRules: 5, now: 0 });
    add(store, 2, T);
    processBatch(store);
    expect(store.listWindows(1, 10)[0]?.count).toBe(2);
  });

  it("doesn't let a rule's output set off rules", () => {
    const store = open();
    store.createRule({ ...RULE, match: { type: "*" }, threshold: 1 }, { maxRules: 5, now: 0 });
    add(store, 1, T);
    processBatch(store);
    processBatch(store);
    processBatch(store);
    expect(triggers(store)).toHaveLength(1);
    expect(store.listWindows(1, 10)[0]?.count).toBe(1);
  });

  it("evaluates conditions against the event's data", () => {
    const store = open();
    store.createRule({ ...RULE, where: { region: "eu" }, threshold: 1 }, { maxRules: 5, now: 0 });
    add(store, 1, T, { data: { region: "us" } });
    add(store, 1, T, { data: { region: "eu" } });
    expect(processBatch(store).triggered).toBe(1);
  });

  it("sets aside an event it can't handle, leaving no partial counts, and carries on", () => {
    const store = open();
    store.createRule({ ...RULE, threshold: 10 }, { maxRules: 5, now: 0 });
    store.createRule({ ...RULE, name: "s", threshold: 10 }, { maxRules: 5, now: 0 });
    const [first, second] = add(store, 2, T);
    /** @type {typeof compileRule} */
    const compile = (rule) => {
      const compiled = compileRule(rule);
      return {
        ...compiled,
        matches: (row, getData) => {
          if (rule.name === "s" && row.seq === first?.seq) throw new Error("It can't be handled.");
          return compiled.matches(row, getData);
        },
      };
    };
    expect(processBatch(store, { compile })).toMatchObject({ processed: 2, deadLettered: 1 });
    expect(store.getDeadLetter(/** @type {number} */ (first?.seq))?.error).toContain(
      "can't be handled",
    );
    expect(store.getDeadLetter(/** @type {number} */ (second?.seq))).toBeUndefined();
    expect(store.listWindows(1, 10)[0]?.count).toBe(1);
    expect(store.listWindows(2, 10)[0]?.count).toBe(1);
  });

  it("describes something thrown that isn't an error", () => {
    const store = open();
    store.createRule(RULE, { maxRules: 5, now: 0 });
    add(store, 1, T);
    /** @type {typeof compileRule} */
    const compile = (rule) => ({
      ...compileRule(rule),
      matches: () => {
        throw "a string";
      },
    });
    processBatch(store, { compile });
    expect(store.getDeadLetter(1)?.error).toBe("Unknown error");
  });

  it("doesn't lose counts from a backlog older than the retention period", () => {
    const store = open();
    store.createRule(RULE, { maxRules: 5, now: 0 });
    const old = Date.now() - 30 * 24 * 60 * 60 * 1000;
    add(store, 3, old);
    processBatch(store, { batchSize: 1 });
    processBatch(store, { batchSize: 1 });
    expect(processBatch(store, { batchSize: 1 }).triggered).toBe(1);
    expect(store.listWindows(1, 10)[0]?.count).toBe(3);
  });

  it("removes a window once processing is well past it", () => {
    const store = open();
    store.createRule(RULE, { maxRules: 5, now: 0 });
    add(store, 1, T);
    processBatch(store);
    expect(store.listWindows(1, 10)).toHaveLength(1);
    add(store, 1, T + 9 * 24 * 60 * 60 * 1000, { type: "other" });
    processBatch(store);
    expect(store.listWindows(1, 10)).toEqual([]);
  });

  it("limits a batch by size as well as by count", () => {
    const store = open();
    add(store, 3, T);
    expect(processBatch(store, { maxChars: 1 })).toMatchObject({ processed: 1, checkpoint: 1 });
  });

  it("won't double count if two processors race", () => {
    const path = tempDb();
    const one = open(path);
    const two = new Store(path, { sync: "normal", migrate: false });
    onCleanup(() => two.close());
    one.createRule(RULE, { maxRules: 5, now: 0 });
    add(one, 3, T);
    // The second moves the checkpoint while the first is between reading and saving.
    /** @type {typeof compileRule} */
    const compile = (rule) => {
      processBatch(two);
      return compileRule(rule);
    };
    expect(() => processBatch(one, { compile })).toThrow("checkpoint moved");
    expect(one.listWindows(1, 10)[0]?.count).toBe(3);
    expect(triggers(one)).toHaveLength(1);
  });
});

describe("the processing loop", () => {
  it("processes everything, then waits until told to stop", async () => {
    const store = open();
    add(store, 5, T);
    /** @type {Record<string, unknown>[]} */
    const reports = [];
    let waits = 0;
    await runProcessorLoop(store, {
      batchSize: 2,
      shouldStop: () => waits >= 1,
      wait: () => {
        waits += 1;
        return Promise.resolve();
      },
      report: (message) => reports.push(message),
    });
    expect(store.checkpoint()).toBe(5);
    expect(reports.map((report) => report["processed"])).toEqual([2, 2, 1]);
  });

  it("carries on without waiting after a batch that stopped early because of its size", async () => {
    const store = open();
    add(store, 3, T);
    /** @type {number[]} */
    const checkpointsAtWait = [];
    let done = false;
    await runProcessorLoop(store, {
      maxChars: 1,
      shouldStop: () => done,
      wait: () => {
        checkpointsAtWait.push(store.checkpoint());
        done = true;
        return Promise.resolve();
      },
      report: () => undefined,
    });
    expect(checkpointsAtWait).toEqual([3]);
  });

  it("reports where it starts, even with nothing to do", async () => {
    /** @type {Record<string, unknown>[]} */
    const reports = [];
    let done = false;
    await runProcessorLoop(open(), {
      shouldStop: () => done,
      wait: () => {
        done = true;
        return Promise.resolve();
      },
      report: (message) => reports.push(message),
    });
    expect(reports).toEqual([
      { type: "progress", processed: 0, triggered: 0, deadLettered: 0, checkpoint: 0 },
    ]);
  });

  it("retries a failed batch after longer and longer waits, then recovers", async () => {
    const store = open();
    store.createRule(RULE, { maxRules: 5, now: 0 });
    add(store, 1, T);
    let attempts = 0;
    /** @type {number[]} */
    const waits = [];
    /** @type {Record<string, unknown>[]} */
    const reports = [];
    await runProcessorLoop(store, {
      shouldStop: () => store.checkpoint() === 1,
      wait: (milliseconds) => {
        waits.push(milliseconds);
        return Promise.resolve();
      },
      report: (message) => reports.push(message),
      compile: (rule) => {
        attempts += 1;
        if (attempts <= 3) throw new Error("The disk is on fire.");
        return compileRule(rule);
      },
    });
    expect(waits.slice(0, 3)).toEqual([100, 200, 400]);
    expect(reports.filter((report) => report["type"] === "failure")).toHaveLength(3);
    expect(reports.at(-1)).toMatchObject({ type: "progress", processed: 1 });
  });

  it("stops backing off at a limit", async () => {
    const store = open();
    store.createRule(RULE, { maxRules: 5, now: 0 });
    add(store, 1, T);
    /** @type {number[]} */
    const waits = [];
    await runProcessorLoop(store, {
      shouldStop: () => waits.length >= 12,
      wait: (milliseconds) => {
        waits.push(milliseconds);
        return Promise.resolve();
      },
      report: () => undefined,
      compile: () => {
        throw new Error("Still broken.");
      },
    });
    expect(waits.at(-1)).toBe(30_000);
  });
});

describe("the processor thread", () => {
  /** @type {string[]} */
  let lines = [];
  const log = createLogger({ level: "debug", write: (line) => lines.push(line) });
  const fixture = (/** @type {string} */ name) => new URL(`./fixtures/${name}`, import.meta.url);

  /** @param {Partial<Parameters<typeof startProcessor>[0]>} [options] */
  function start(options = {}) {
    lines = [];
    const dbPath = tempDb();
    const store = open(dbPath);
    const processor = startProcessor({ dbPath, sync: "normal", log, ...options });
    onCleanup(() => processor.stop());
    return { store, processor };
  }

  it("works through a backlog on a real thread, and reports back", async () => {
    /** @type {{ triggered: number }[]} */
    const progress = [];
    const { store, processor } = start({ onProgress: (message) => progress.push(message) });
    store.createRule(RULE, { maxRules: 5, now: 0 });
    add(store, 1200, Date.now());
    processor.wake();
    processor.wake();
    await eventually(() => processor.status().checkpoint === 1201 || store.checkpoint() === 1201);
    expect(triggers(store)).toHaveLength(1);
    await eventually(() => progress.some((message) => message.triggered === 1));
    expect(processor.status().running).toBe(true);
  });

  it("stops when asked", async () => {
    const { processor } = start();
    await eventually(() => processor.status().running);
    await processor.stop();
    expect(processor.status().running).toBe(false);
  });

  it("restarts a thread that dies, waiting longer each time", async () => {
    const { processor } = start({
      workerUrl: fixture("crash-worker.js"),
      restartBaseMs: 5,
      restartMaxMs: 20,
    });
    await eventually(() => processor.status().restarts >= 4);
    const delays = lines
      .filter((line) => line.includes("restarting"))
      .map((line) => JSON.parse(line).delay_ms);
    expect(delays.slice(0, 4)).toEqual([5, 10, 20, 20]);
    expect(lines.some((line) => line.includes("processor thread crashed"))).toBe(true);
  });

  it("forgets past crashes once a thread makes progress", async () => {
    const { processor } = start({
      workerUrl: fixture("progress-then-exit-worker.js"),
      restartBaseMs: 5,
      restartMaxMs: 1000,
    });
    await eventually(() => processor.status().restarts >= 3);
    const delays = lines
      .filter((line) => line.includes("restarting"))
      .map((line) => JSON.parse(line).delay_ms);
    expect(new Set(delays)).toEqual(new Set([5]));
  });

  it("logs a failed batch", async () => {
    const { processor } = start({ workerUrl: fixture("failure-worker.js") });
    await eventually(() => lines.some((line) => line.includes("processor batch failed")));
    expect(processor.status().running).toBe(true);
  });

  it("doesn't restart while it's stopping", async () => {
    const { processor } = start({
      workerUrl: fixture("crash-worker.js"),
      restartBaseMs: 60_000,
      restartMaxMs: 60_000,
    });
    await eventually(() => processor.status().restarts === 1);
    await processor.stop();
    expect(processor.status().running).toBe(false);
    expect(processor.status().restarts).toBe(1);
  });

  it("ends a thread that won't stop", async () => {
    const { processor } = start({
      workerUrl: fixture("stubborn-worker.js"),
      stopTimeoutMs: 50,
    });
    await eventually(() => lines.length >= 0 && processor.status().running);
    await new Promise((resolve) => setTimeout(resolve, 100));
    await processor.stop();
    expect(processor.status().running).toBe(false);
  });
});
