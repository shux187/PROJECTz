/** A processor thread whose batches fail, and which stops when asked. */
import { parentPort } from "node:worker_threads";

parentPort?.postMessage({ type: "failure", message: "Error: no", failures: 1 });
parentPort?.on("message", (message) => {
  if (message === "stop") parentPort?.close();
});
