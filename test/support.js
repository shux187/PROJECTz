/** Shared by the tests: real servers on real ports, each with its own database. */

import { randomUUID } from "node:crypto";
import { mkdtempSync, rmSync } from "node:fs";
import { get } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { afterEach } from "vitest";

import { createApp } from "../src/app.js";
import { createLogger } from "../src/log.js";

export const API_KEY = "a-test-key-that-is-long-enough-to-be-accepted";
export const AUTH = { authorization: `Bearer ${API_KEY}` };
export const CE_JSON = { "content-type": "application/cloudevents+json", ...AUTH };
export const NDJSON = { "content-type": "application/x-ndjson", ...AUTH };

/** @type {(() => Promise<void> | void)[]} */
const cleanups = [];

afterEach(async () => {
  for (const cleanup of cleanups.splice(0).reverse()) await cleanup();
});

/** @returns {string} A database path that's removed after the test. */
export function tempDb() {
  const dir = mkdtempSync(join(tmpdir(), "eventflow-test-"));
  cleanups.push(() =>
    rmSync(dir, { recursive: true, force: true, maxRetries: 10, retryDelay: 50 }),
  );
  return join(dir, "events.db");
}

/** @param {() => Promise<void> | void} cleanup */
export function onCleanup(cleanup) {
  cleanups.push(cleanup);
}

/** @param {Record<string, unknown>} [overrides] */
export function event(overrides = {}) {
  return {
    specversion: "1.0",
    id: randomUUID(),
    source: "/test",
    type: "order.created",
    data: { amount: 1 },
    ...overrides,
  };
}

/**
 * @param {Partial<import("../src/config.js").Config>} [overrides]
 * @param {{ workerUrl?: URL }} [options]
 */
export async function startApp(overrides = {}, options = {}) {
  /** @type {string[]} */
  const lines = [];
  const log = createLogger({ level: "debug", write: (line) => lines.push(line) });
  const dbPath = tempDb();
  const app = createApp({
    config: {
      apiKey: API_KEY,
      host: "127.0.0.1",
      port: 0,
      dbPath,
      sync: "normal",
      maxEventBytes: 256 * 1024,
      maxBatchBytes: 64 * 1024 * 1024,
      maxStreams: 10,
      maxRules: 10,
      heartbeatMs: 15_000,
      streamStallMs: 30_000,
      shutdownMs: 2000,
      logLevel: "debug",
      ...overrides,
    },
    log,
    ...options,
  });
  const address = await app.listen();
  const base = `http://127.0.0.1:${address.port}`;
  cleanups.push(() => app.close());

  /**
   * @param {string} path
   * @param {RequestInit} [init]
   */
  const api = (path, init = {}) =>
    fetch(base + path, { ...init, headers: { ...AUTH, ...init.headers } });

  /** @param {unknown} body */
  const post = (body) =>
    fetch(`${base}/v1/events`, {
      method: "POST",
      headers: CE_JSON,
      body: typeof body === "string" ? body : JSON.stringify(body),
    });

  /** @param {Record<string, unknown>} rule */
  const createRule = async (rule) => {
    const response = await api("/v1/rules", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(rule),
    });
    return /** @type {{ id: number, from_seq: number }} */ (await response.json());
  };

  return { app, base, lines, api, post, createRule, dbPath };
}

/**
 * @template T
 * @param {() => T | Promise<T>} check Returns something truthy when it's done.
 * @param {number} [timeoutMs]
 * @returns {Promise<Exclude<T, false | 0 | "" | null | undefined>>}
 */
export async function eventually(check, timeoutMs = 10_000) {
  const deadline = Date.now() + timeoutMs;
  for (;;) {
    const value = await check();
    if (value) return /** @type {Exclude<T, false | 0 | "" | null | undefined>} */ (value);
    if (Date.now() > deadline) throw new Error("It didn't happen in time.");
    await new Promise((resolve) => setTimeout(resolve, 10));
  }
}

/**
 * Opens an event stream with a real client, and collects what arrives.
 *
 * @param {string} url
 * @param {Record<string, string>} [headers]
 * @returns {Promise<{
 *   res: import("node:http").IncomingMessage,
 *   frames: { id?: string, data?: any, comment?: string, retry?: string }[],
 *   ended: Promise<unknown>,
 *   close: () => Promise<void>,
 * }>}
 */
export function openStream(url, headers = {}) {
  return new Promise((resolve, reject) => {
    const req = get(url, { headers: { ...AUTH, ...headers } }, (res) => {
      /** @type {{ id?: string, data?: any, comment?: string, retry?: string }[]} */
      const frames = [];
      let buffer = "";
      res.setEncoding("utf8");
      res.on("data", (/** @type {string} */ text) => {
        buffer += text;
        for (;;) {
          const end = buffer.indexOf("\n\n");
          if (end === -1) break;
          /** @type {{ id?: string, data?: any, comment?: string, retry?: string }} */
          const frame = {};
          for (const line of buffer.slice(0, end).split("\n")) {
            if (line.startsWith("id: ")) frame.id = line.slice(4);
            else if (line.startsWith("data: ")) frame.data = JSON.parse(line.slice(6));
            else if (line.startsWith("retry: ")) frame.retry = line.slice(7);
            else if (line.startsWith(": ")) frame.comment = line.slice(2);
          }
          frames.push(frame);
          buffer = buffer.slice(end + 2);
        }
      });
      const ended = new Promise((done) => res.once("close", done));
      res.on("error", () => undefined);
      const close = async () => {
        req.destroy();
        await ended;
      };
      cleanups.push(close);
      resolve({ res, frames, ended, close });
    });
    req.on("error", reject);
  });
}
