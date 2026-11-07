/**
 * Applies rules to the log, in order. It reads and works out a batch without holding SQLite's write
 * lock, then saves the whole result in one short transaction, so ingestion is rarely kept waiting.
 */

import { setImmediate as yieldToEventLoop } from "node:timers/promises";

import { RESERVED_SOURCE_PREFIX } from "./cloudevents.js";
import { compileRule, triggerEvent } from "./rules.js";

export const BATCH_SIZE = 500;
// 500 events of the largest size would otherwise be 128 MiB in memory at once.
const BATCH_CHARS = 8 * 1024 * 1024;
const POLL_MS = 1000;
const MAX_RETRY_DELAY_MS = 30_000;
// Longer than the longest window a rule can have, so a window that's still open is never deleted.
const WINDOW_RETENTION_MS = 8 * 24 * 60 * 60 * 1000;

/**
 * @typedef {import("./store.js").Store} Store
 * @typedef {import("./store.js").WindowChange} WindowChange
 * @typedef {{
 *   processed: number,
 *   triggered: number,
 *   deadLettered: number,
 *   checkpoint: number,
 * }} BatchResult
 */

/** @param {unknown} error */
function describeFailure(error) {
  const text = error instanceof Error ? `${error.name}: ${error.message}` : "Unknown error";
  return text.slice(0, 200);
}

/**
 * @param {Store} store
 * @param {{
 *   batchSize?: number,
 *   maxChars?: number,
 *   now?: () => number,
 *   compile?: typeof compileRule,
 * }} [options]
 * @returns {BatchResult}
 */
export function processBatch(store, options = {}) {
  const {
    batchSize = BATCH_SIZE,
    maxChars = BATCH_CHARS,
    now = Date.now,
    compile = compileRule,
  } = options;
  const from = store.checkpoint();
  const rows = store.readEvents({ after: from, limit: batchSize, maxChars });
  const last = rows.at(-1);
  if (last === undefined) {
    return { processed: 0, triggered: 0, deadLettered: 0, checkpoint: from };
  }

  const rules = store.listRules().map((rule) => compile(rule));
  /** @type {Map<string, WindowChange>} */
  const windows = new Map();
  /** @type {{ seq: number, error: string }[]} */
  const dead = [];
  let triggered = 0;

  for (const row of rows) {
    // A rule's own output doesn't feed rules, so a rule can't set itself off.
    if (row.source.startsWith(RESERVED_SOURCE_PREFIX)) continue;

    /** @type {unknown} */
    let data;
    let parsed = false;
    const getData = () => {
      if (!parsed) {
        data = /** @type {{ data?: unknown }} */ (JSON.parse(row.raw)).data;
        parsed = true;
      }
      return data;
    };

    // Matching comes first, so one bad event leaves no partial counts behind it.
    let hits;
    try {
      hits = rules.filter((rule) => row.seq > rule.fromSeq && rule.matches(row, getData));
    } catch (error) {
      dead.push({ seq: row.seq, error: describeFailure(error) });
      continue;
    }

    for (const rule of hits) {
      const group = rule.groupOf(row);
      const windowStart = Math.floor(row.received_at / rule.windowMs) * rule.windowMs;
      const key = JSON.stringify([rule.id, group, windowStart]);
      let change = windows.get(key);
      if (change === undefined) {
        const saved = store.getWindow(rule.id, group, windowStart);
        change = {
          ruleId: rule.id,
          group,
          windowStart,
          count: saved?.count ?? 0,
          trigger: null,
        };
        windows.set(key, change);
      }
      change.count += 1;
      if (change.count === rule.threshold) {
        change.trigger = triggerEvent(rule, group, windowStart, row);
        triggered += 1;
      }
    }
  }

  store.applyBatch({
    from,
    to: last.seq,
    windows: [...windows.values()],
    dead,
    now: now(),
    // Measured from these events, not the clock, so a long backlog can't delete windows it still needs.
    pruneBefore: last.received_at - WINDOW_RETENTION_MS,
  });
  return { processed: rows.length, triggered, deadLettered: dead.length, checkpoint: last.seq };
}

/**
 * Keeps processing until told to stop, waiting when there's nothing to do. A failed batch is retried
 * from the same checkpoint, after a longer wait each time.
 *
 * @param {Store} store
 * @param {{
 *   shouldStop: () => boolean,
 *   wait: (milliseconds: number) => Promise<void>,
 *   report: (message: Record<string, unknown>) => void,
 *   batchSize?: number,
 *   maxChars?: number,
 *   compile?: typeof compileRule,
 * }} options
 */
export async function runProcessorLoop(store, options) {
  const {
    shouldStop,
    wait,
    report,
    batchSize = BATCH_SIZE,
    maxChars = BATCH_CHARS,
    compile = compileRule,
  } = options;
  let failures = 0;
  let first = true;
  while (!shouldStop()) {
    try {
      const result = processBatch(store, { batchSize, maxChars, compile });
      failures = 0;
      if (result.processed > 0 || first) report({ type: "progress", ...result });
      first = false;
      if (result.processed === 0) await wait(POLL_MS);
      else await yieldToEventLoop();
    } catch (error) {
      failures += 1;
      report({ type: "failure", message: describeFailure(error), failures });
      await wait(Math.min(MAX_RETRY_DELAY_MS, 100 * 2 ** (failures - 1)));
    }
  }
}
