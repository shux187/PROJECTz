/**
 * Runs the processor on its own thread, so a large backlog can't hold up HTTP requests. SQLite calls
 * block whichever thread makes them, so this is what keeps that work off the event loop.
 */

import { parentPort, workerData } from "node:worker_threads";

import { runProcessorLoop } from "./processor-core.js";
import { Store } from "./store.js";

if (parentPort === null) throw new Error("This file only runs as a worker thread.");
const port = parentPort;
const { dbPath, sync } = /** @type {{ dbPath: string, sync: "full" | "normal" }} */ (workerData);

const store = new Store(dbPath, { sync, migrate: false });
let stopping = false;
/** @type {(() => void) | null} */
let endWait = null;

port.on("message", (message) => {
  if (message === "stop") stopping = true;
  endWait?.();
});

/** @param {number} milliseconds */
const wait = (milliseconds) =>
  new Promise((resolve) => {
    const finish = () => {
      clearTimeout(timer);
      endWait = null;
      resolve(undefined);
    };
    const timer = setTimeout(finish, milliseconds);
    endWait = finish;
  });

await runProcessorLoop(store, {
  shouldStop: () => stopping,
  wait: /** @type {(milliseconds: number) => Promise<void>} */ (wait),
  report: (message) => port.postMessage(message),
});
store.close();
port.close();
