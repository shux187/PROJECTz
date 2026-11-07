/** Starts the processor thread, and restarts it if it dies. */

import { once } from "node:events";
import { Worker } from "node:worker_threads";

const DEFAULT_WORKER = new URL("./processor-worker.js", import.meta.url);

/**
 * @typedef {{
 *   wake: () => void,
 *   stop: () => Promise<void>,
 *   status: () => { running: boolean, checkpoint: number, restarts: number, deadLettered: number },
 * }} Processor
 */

/**
 * @param {{
 *   dbPath: string,
 *   sync: "full" | "normal",
 *   log: import("./log.js").Logger,
 *   onProgress?: (message: { triggered: number, processed: number }) => void,
 *   workerUrl?: URL,
 *   restartBaseMs?: number,
 *   restartMaxMs?: number,
 *   stopTimeoutMs?: number,
 * }} options
 * @returns {Processor}
 */
export function startProcessor(options) {
  const {
    dbPath,
    sync,
    log,
    onProgress = () => undefined,
    workerUrl = DEFAULT_WORKER,
    restartBaseMs = 100,
    restartMaxMs = 30_000,
    stopTimeoutMs = 5000,
  } = options;

  /** @type {Worker | null} */
  let worker = null;
  /** @type {NodeJS.Timeout | null} */
  let restartTimer = null;
  let stopping = false;
  let wakePending = false;
  let crashes = 0;
  let restarts = 0;
  let checkpoint = 0;
  let deadLettered = 0;

  const start = () => {
    restartTimer = null;
    const thread = new Worker(workerUrl, { workerData: { dbPath, sync } });
    worker = thread;
    thread.on("message", (/** @type {Record<string, unknown>} */ message) => {
      if (message["type"] === "progress") {
        crashes = 0;
        checkpoint = /** @type {number} */ (message["checkpoint"]);
        deadLettered += Number(message["deadLettered"]);
        onProgress(/** @type {{ triggered: number, processed: number }} */ (message));
      } else if (message["type"] === "failure") {
        log.error("processor batch failed", {
          detail: message["message"],
          failures: message["failures"],
        });
      }
    });
    thread.on("error", (error) => {
      log.error("processor thread crashed", { error });
    });
    thread.on("exit", (code) => {
      worker = null;
      if (stopping) return;
      crashes += 1;
      restarts += 1;
      const delay = Math.min(restartMaxMs, restartBaseMs * 2 ** (crashes - 1));
      log.warn("restarting the processor thread", { exit_code: code, delay_ms: delay });
      restartTimer = setTimeout(start, delay);
      restartTimer.unref();
    });
  };

  start();

  return {
    wake() {
      // A burst of events in one tick only needs one wake-up.
      if (wakePending) return;
      wakePending = true;
      setImmediate(() => {
        wakePending = false;
        worker?.postMessage("wake");
      });
    },

    async stop() {
      stopping = true;
      if (restartTimer !== null) clearTimeout(restartTimer);
      const thread = worker;
      if (thread === null) return;
      const exited = once(thread, "exit");
      thread.postMessage("stop");
      const timer = setTimeout(() => void thread.terminate(), stopTimeoutMs);
      await exited;
      clearTimeout(timer);
    },

    status() {
      return { running: worker !== null, checkpoint, restarts, deadLettered };
    },
  };
}
