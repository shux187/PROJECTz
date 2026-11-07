import { describe, expect, it } from "vitest";

import { ConfigError, loadConfig } from "../src/config.js";
import { requestContext, createLogger } from "../src/log.js";
import { Metrics } from "../src/metrics.js";
import { API_KEY } from "./support.js";

/** @param {Record<string, string>} env */
const config = (env = {}) => loadConfig({ EVENTFLOW_API_KEY: API_KEY, ...env });

describe("settings", () => {
  it("has safe defaults", () => {
    expect(config()).toMatchObject({
      host: "127.0.0.1",
      port: 8080,
      dbPath: "eventflow.db",
      sync: "full",
      maxEventBytes: 262144,
      maxBatchBytes: 67108864,
      logLevel: "info",
    });
  });

  it("reads what it's given, and can't be changed afterwards", () => {
    const loaded = config({
      EVENTFLOW_HOST: "0.0.0.0",
      EVENTFLOW_PORT: "0",
      EVENTFLOW_DB: "x.db",
      EVENTFLOW_SYNC: "normal",
      EVENTFLOW_MAX_EVENT_BYTES: "65536",
      EVENTFLOW_LOG_LEVEL: "debug",
    });
    expect(loaded).toMatchObject({ host: "0.0.0.0", port: 0, dbPath: "x.db", sync: "normal" });
    expect(Object.isFrozen(loaded)).toBe(true);
  });

  it("treats empty as not set", () => {
    expect(config({ EVENTFLOW_PORT: "", EVENTFLOW_SYNC: "", EVENTFLOW_DB: "" }).port).toBe(8080);
  });

  it("needs a key, and doesn't repeat one that's too short", () => {
    expect(() => loadConfig({})).toThrow("EVENTFLOW_API_KEY");
    try {
      loadConfig({ EVENTFLOW_API_KEY: "short-secret" });
      throw new Error("It should have been refused.");
    } catch (error) {
      expect(/** @type {Error} */ (error).message).not.toContain("short-secret");
    }
  });

  it.each([
    ["EVENTFLOW_PORT", "70000"],
    ["EVENTFLOW_PORT", "abc"],
    ["EVENTFLOW_PORT", "-1"],
    ["EVENTFLOW_PORT", "1e3"],
    ["EVENTFLOW_SYNC", "off"],
    ["EVENTFLOW_LOG_LEVEL", "loud"],
    ["EVENTFLOW_DB", ":memory:"],
    ["EVENTFLOW_DB", "file:x.db"],
    ["EVENTFLOW_MAX_EVENT_BYTES", "1000"],
    ["EVENTFLOW_MAX_BATCH_BYTES", "1"],
    ["EVENTFLOW_MAX_STREAMS", "0"],
    ["EVENTFLOW_MAX_RULES", "0"],
    ["EVENTFLOW_HEARTBEAT_MS", "0"],
    ["EVENTFLOW_STREAM_STALL_MS", "0"],
    ["EVENTFLOW_SHUTDOWN_MS", "0"],
  ])("refuses %s=%s", (name, value) => {
    expect(() => config({ [name]: value })).toThrow(name);
  });

  it("refuses a batch limit below the event limit", () => {
    expect(() =>
      config({ EVENTFLOW_MAX_EVENT_BYTES: "100000", EVENTFLOW_MAX_BATCH_BYTES: "70000" }),
    ).toThrow("can't be less than");
  });

  it("reports every problem at once", () => {
    try {
      loadConfig({ EVENTFLOW_PORT: "x" });
      throw new Error("It should have been refused.");
    } catch (error) {
      expect(error).toBeInstanceOf(ConfigError);
      expect(/** @type {ConfigError} */ (error).problems).toHaveLength(2);
    }
  });
});

describe("logging", () => {
  /** @param {import("../src/log.js").LogLevel} [level] */
  function capture(level) {
    /** @type {any[]} */
    const records = [];
    const log = createLogger({
      ...(level === undefined ? {} : { level }),
      write: (line) => records.push(JSON.parse(line)),
      now: () => new Date(0),
    });
    return { records, log };
  }

  it("writes one JSON object, with the time and level", () => {
    const { records, log } = capture();
    log.info("hello", { count: 1 });
    expect(records).toEqual([
      { time: "1970-01-01T00:00:00.000Z", level: "info", message: "hello", count: 1 },
    ]);
  });

  it("leaves out anything below its level", () => {
    const { records, log } = capture("warn");
    log.debug("a");
    log.info("b");
    log.warn("c");
    log.error("d");
    expect(records.map((record) => record.message)).toEqual(["c", "d"]);
  });

  it("includes the request ID, however deep the call", async () => {
    const { records, log } = capture();
    await requestContext.run({ requestId: "r-1" }, async () => {
      await new Promise((resolve) => setImmediate(resolve));
      log.info("inside");
    });
    log.info("outside");
    expect(records[0].request_id).toBe("r-1");
    expect(records[1].request_id).toBeUndefined();
  });

  it("describes an error", () => {
    const { records, log } = capture();
    log.error("failed", { error: new TypeError("nope") });
    expect(records[0].error).toMatchObject({ name: "TypeError", message: "nope" });
    expect(records[0].error.stack).toContain("TypeError");
  });

  it("can't be broken up by a newline in a value", () => {
    /** @type {string[]} */
    const lines = [];
    createLogger({ write: (line) => lines.push(line) }).info("a\nb", { c: "d\ne" });
    expect(lines).toHaveLength(1);
    expect(lines[0]).not.toContain("\n");
  });

  it("writes to standard output by default", () => {
    expect(() => createLogger({ level: "error" }).info("not written")).not.toThrow();
  });
});

describe("metrics", () => {
  it("escapes label values", () => {
    const metrics = new Metrics();
    metrics.increment("eventflow_events_rejected_total", { reason: 'a"b\\c\nd' });
    expect(metrics.render([])).toContain('reason="a\\"b\\\\c\\nd"');
  });

  it("adds up", () => {
    const metrics = new Metrics();
    metrics.increment("eventflow_events_accepted_total");
    metrics.increment("eventflow_events_accepted_total", {}, 4);
    expect(metrics.render([])).toContain("eventflow_events_accepted_total 5");
  });
});
