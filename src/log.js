/** Structured logs, one JSON object per line, carrying the request ID without passing it around. */

import { AsyncLocalStorage } from "node:async_hooks";

/** @type {AsyncLocalStorage<{ requestId: string }>} */
export const requestContext = new AsyncLocalStorage();

const LEVELS = { debug: 10, info: 20, warn: 30, error: 40 };

/**
 * @typedef {keyof typeof LEVELS} LogLevel
 * @typedef {{
 *   debug: (message: string, fields?: Record<string, unknown>) => void,
 *   info: (message: string, fields?: Record<string, unknown>) => void,
 *   warn: (message: string, fields?: Record<string, unknown>) => void,
 *   error: (message: string, fields?: Record<string, unknown>) => void,
 * }} Logger
 */

/**
 * @param {unknown} value
 * @returns {unknown}
 */
function describe(value) {
  return value instanceof Error
    ? { name: value.name, message: value.message, stack: value.stack }
    : value;
}

/**
 * Callers must not pass secrets or event data: nothing here can tell what's sensitive.
 *
 * @param {{ level?: LogLevel, write?: (line: string) => void, now?: () => Date }} [options]
 * @returns {Logger}
 */
export function createLogger(options = {}) {
  const threshold = LEVELS[options.level ?? "info"];
  const write = options.write ?? ((line) => void process.stdout.write(`${line}\n`));
  const now = options.now ?? (() => new Date());

  /** @param {LogLevel} level */
  const at = (level) => {
    /**
     * @param {string} message
     * @param {Record<string, unknown>} [fields]
     */
    return (message, fields = {}) => {
      if (LEVELS[level] < threshold) return;
      const record = {
        time: now().toISOString(),
        level,
        message,
        ...(requestContext.getStore() && { request_id: requestContext.getStore()?.requestId }),
        ...Object.fromEntries(Object.entries(fields).map(([key, val]) => [key, describe(val)])),
      };
      write(JSON.stringify(record));
    };
  };
  return { debug: at("debug"), info: at("info"), warn: at("warn"), error: at("error") };
}
